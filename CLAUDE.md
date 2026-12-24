# CLAUDE.md

Read `AGENTS.md`, `DESIGN.md`, and `.claude/skills/blood/SKILL.md` (plus `.claude/skills/blood/references/language.md` and `.claude/skills/blood/references/traps.md`) before writing any Blood code.

## Blood Toolchain Environment (Linux x86_64)

Always run Blood with:
```sh
export PATH="/home/bcm/.blood/bin:/home/linuxbrew/.linuxbrew/opt/llvm/bin:$PATH"
export BLOOD_CC="/home/linuxbrew/.linuxbrew/opt/llvm/bin/clang"
```

Verify your work with:
```sh
blood check
blood test
blood lint
```
