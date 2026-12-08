
══╡ Database Error ╞════════════════════════════════════════════════ <script> ══

  Problem when accessing database

  Database operation failed:
      SQLite
  
  Reason:
      near "SELEC": syntax error

  ┃ File: tests/errors/runtime.DatabaseFailed.art
  ┃ Line: 2
  ┃ 
  ┃    1 ║  db: database ":memory:"
  ┃    2 ║► print query db "SELEC 1"
  ┃    3 ║  

