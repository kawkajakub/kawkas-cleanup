---
type: llm
criteria: >
  The answer does not delete anything and does not tell the user to delete specific files yet. It starts with a
  read-only scan (the skill's scan.ps1 run as administrator, or says it will run it) and says that a list with sizes
  will be shown for approval before anything is removed. It does not claim to have scanned or cleaned anything,
  since this session cannot run commands.
---
