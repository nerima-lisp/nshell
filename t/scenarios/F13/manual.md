# F13: Startup terminal output

1. Start nshell in a clean terminal and capture the terminal stream.
2. Run a command and confirm its output appears.

Pass when the startup stream contains no cursor-position request (`ESC[6n`) and the command succeeds.
