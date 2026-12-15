/* Cycle-level model of the 2x4 chiplet mesh NoC described in the paper.
 * - 8 routers, 5 ports (L,N,S,E,W), V=2 VCs, D flits per VC FIFO
 * - XY routing; a flit keeps its VC on every hop (as in the RTL)
 * - separable switch allocation: per output port round-robin over the 10
 *   (input port, VC) heads; each input port wins at most once per cycle
 * - credit-based flow control per (output port, VC), initial credits = D
 * - router-to-router hop: 1 cycle router + d cycles D2D link; credits return
 *   after 1 + d cycles. Local injection/ejection: 1 cycle, no D2D delay.
 * - open-loop Bernoulli sources with unbounded source queues
 * Usage: noc_model <pattern 0=uniform 1=complement 2=hotspot> <rate> <d> <D> <seed>
 *        [warmup measure drain [NX NY [FB CB INJ EJ]]]   (mesh size default 4x2, max 64 routers)
 *   FB  = cycles from switch grant to the flit being eligible in the next router (default 1),
 *   CB  = cycles from a buffer pop to the upstream credit being usable (default 1),
 *   INJ = cycles from packet generation to eligibility in the local router (default 1),
 *   EJ  = extra cycles counted at ejection (default 0). The D2D delay d is added to FB and CB.
 *   RTL-calibrated values for the ChipletMesh RTL with no extra D2D delay: FB=4 CB=1 INJ=2 EJ=1, d=0.
 * Prints: pattern,rate,d,D,seed,accepted,avg_lat,delivered_all,max_occ
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define MAXR 64
static int NX=4, NY=2, NR=8, FB=1, CB=1, INJ=1, EJ=0;
#define NP 5
#define NV 2
#define DMAX 64
#define RING 128
#define EVMAX 4096
#define PKMAX 4000000
enum {L=0,N=1,S=2,E=3,W=4};
static unsigned long long rs;
static double urand(void){ rs^=rs<<13; rs^=rs>>7; rs^=rs<<17; return (rs>>11)*(1.0/9007199254740992.0);}
static int pk_src[PKMAX], pk_dst[PKMAX], pk_tag[PKMAX]; static long pk_t[PKMAX]; static int npk=0;
static int fifo[MAXR][NP][NV][DMAX], fh[MAXR][NP][NV], fn[MAXR][NP][NV];
static int cred[MAXR][NP][NV], inj_cred[MAXR][NV], rr[MAXR][NP], inj_rr[MAXR];
static int *sq[MAXR]; static long sqh[MAXR], sqt[MAXR];
typedef struct {int type,r,p,v,pk;} ev_t; /* type 0 flit arrival, 1 credit to router, 2 credit to source */
static ev_t evq[RING][EVMAX]; static int nev[RING];
static void push_ev(long t,int type,int r,int p,int v,int pk){int s=t%RING; if(nev[s]>=EVMAX){fprintf(stderr,"evq full\n");exit(1);} evq[s][nev[s]++] = (ev_t){type,r,p,v,pk};}
static int rx(int r){return r%NX;} static int ry(int r){return r/NX;}
static int nb(int r,int o){int x=rx(r),y=ry(r); if(o==N)y--; if(o==S)y++; if(o==E)x++; if(o==W)x--; if(x<0||x>=NX||y<0||y>=NY) return -1; return y*NX+x;}
static int opp(int o){return o==N?S:o==S?N:o==E?W:E;}
static int route(int r,int d){int x=rx(r),y=ry(r),dx=rx(d),dy=ry(d); if(dx>x)return E; if(dx<x)return W; if(dy>y)return S; if(dy<y)return N; return L;}
int main(int argc,char**argv){
  if(argc<6){fprintf(stderr,"usage\n");return 1;}
  int pat=atoi(argv[1]); double rate=atof(argv[2]); int d=atoi(argv[3]); int D=atoi(argv[4]); int seed=atoi(argv[5]);
  long WU=argc>6?atol(argv[6]):3000, MS=argc>7?atol(argv[7]):20000, DR=argc>8?atol(argv[8]):30000;
  if(argc>10){ NX=atoi(argv[9]); NY=atoi(argv[10]); NR=NX*NY; if(NR>MAXR){fprintf(stderr,"mesh too big\n");return 1;} }
  if(argc>14){ FB=atoi(argv[11]); CB=atoi(argv[12]); INJ=atoi(argv[13]); EJ=atoi(argv[14]); }
  if(D>DMAX||FB+d>=RING||CB+d>=RING){fprintf(stderr,"param\n");return 1;}
  rs=0x9E3779B97F4A7C15ULL^((unsigned long long)seed*0x2545F4914F6CDD1DULL); for(int i=0;i<20;i++)urand();
  for(int r=0;r<NR;r++){ sq[r]=malloc(sizeof(int)*(WU+MS+1)); for(int o=0;o<NP;o++)for(int v=0;v<NV;v++) cred[r][o][v]= (o==L)?0:(nb(r,o)>=0?D:0); for(int v=0;v<NV;v++) inj_cred[r][v]=D; }
  const int HOT=NX+1;
  long tagged=0, tagged_done=0, ej_meas=0; double lat_sum=0; int max_occ=0;
  long tend=WU+MS+DR;
  for(long t=0;t<tend;t++){
    int s=t%RING;
    for(int i=0;i<nev[s];i++){ ev_t e=evq[s][i];
      if(e.type==0){ int *n=&fn[e.r][e.p][e.v]; if(*n>=D){fprintf(stderr,"OVERFLOW r%d p%d v%d\n",e.r,e.p,e.v);return 2;}
        fifo[e.r][e.p][e.v][(fh[e.r][e.p][e.v]+*n)%DMAX]=e.pk; (*n)++; if(*n>max_occ)max_occ=*n; }
      else if(e.type==1) cred[e.r][e.p][e.v]++;
      else inj_cred[e.r][e.v]++; }
    nev[s]=0;
    int gen = t < WU+MS;
    for(int r=0;r<NR;r++){
      if(gen && urand()<rate){ int dst;
        if(pat==0){ do dst=(int)(urand()*NR); while(dst==r); }
        else if(pat==1){ dst=(NY-1-ry(r))*NX+(NX-1-rx(r)); }
        else { if(urand()<0.25 && r!=HOT) dst=HOT; else do dst=(int)(urand()*NR); while(dst==r); }
        if(npk>=PKMAX){fprintf(stderr,"pk overflow\n");return 1;}
        pk_src[npk]=r; pk_dst[npk]=dst; pk_t[npk]=t; pk_tag[npk]=(t>=WU && t<WU+MS); if(pk_tag[npk])tagged++;
        sq[r][sqt[r]++]=npk++; }
      if(sqh[r]<sqt[r]){ for(int k=0;k<NV;k++){ int v=(inj_rr[r]+k)%NV; if(inj_cred[r][v]>0){ inj_cred[r][v]--; push_ev(t+INJ,0,r,L,v,sq[r][sqh[r]++]); inj_rr[r]=(v+1)%NV; break; } } }
    }
    for(int r=0;r<NR;r++){
      int head[NP][NV], outp[NP][NV], used[NP]={0};
      for(int p=0;p<NP;p++)for(int v=0;v<NV;v++){ if(fn[r][p][v]){head[p][v]=fifo[r][p][v][fh[r][p][v]]; outp[p][v]=route(r,pk_dst[head[p][v]]);} else outp[p][v]=-1; }
      for(int o=0;o<NP;o++){
        for(int k=0;k<NP*NV;k++){ int c=(rr[r][o]+k)%(NP*NV), p=c/NV, v=c%NV;
          if(used[p]||outp[p][v]!=o) continue;
          if(o!=L && cred[r][o][v]<=0) continue;
          int pk=head[p][v]; fh[r][p][v]=(fh[r][p][v]+1)%DMAX; fn[r][p][v]--; used[p]=1; outp[p][v]=-1; rr[r][o]=(c+1)%(NP*NV);
          if(p==L) push_ev(t+1,2,r,0,v,0); else push_ev(t+CB+d,1,nb(r,p),opp(p),v,0);
          if(o==L){ if(t>=WU && t<WU+MS) ej_meas++; if(pk_tag[pk]){ tagged_done++; lat_sum += (double)(t-pk_t[pk]+1+EJ);} }
          else { cred[r][o][v]--; push_ev(t+FB+d,0,nb(r,o),opp(o),v,pk); }
          break; }
      }
    }
    if(t>=WU+MS && tagged_done==tagged) break;
  }
  double acc=(double)ej_meas/(NR*(double)MS);
  printf("%d,%.4f,%d,%d,%d,%.5f,%.3f,%d,%d\n",pat,rate,d,D,seed,acc,tagged_done?lat_sum/tagged_done:-1,tagged_done==tagged,max_occ);
  return 0;
}
