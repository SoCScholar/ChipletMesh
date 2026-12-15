# Choosing a license (not done yet)

No `LICENSE` file is in the repository on purpose. Two things must be settled by the authors first.

1. **Who owns the code?** Work done as an employee or student of Hochschule München may belong to the
   university or fall under its rules. Ask the technology-transfer or legal office, and ask Prof. Wallentowitz.
2. **Which license?** Common choices for open hardware and research code:

| License | What it means in one line |
|---|---|
| Apache-2.0 | Permissive, with an explicit patent grant. Used by OpenTitan and many CHIPS Alliance projects. |
| Solderpad 2.1 (Apache-based) | Apache-2.0 with wording written for hardware. Used by PULP and CVA6. |
| MIT / BSD-3-Clause | Permissive, short, no patent clause. |
| GPL-3.0 / LGPL | Derived designs must stay open. Fewer companies will touch it. |

After you decide: add `LICENSE`, set `license:` in `CITATION.cff`, and add a license badge to the README.
