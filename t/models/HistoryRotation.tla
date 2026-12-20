------------------------ MODULE HistoryRotation ------------------------
EXTENDS Naturals, FiniteSets

CONSTANT Slots
VARIABLES active, archives, phase, index, retries, temporary
vars == <<active, archives, phase, index, retries, temporary>>

Init == /\ active = {"old", "new"}
        /\ archives = [n \in 1..Slots |->
             IF n = 1 THEN {"first"} ELSE IF n = 2 THEN {"second"} ELSE {}]
        /\ phase = "link"
        /\ index = 2
        /\ retries = 0
        /\ temporary = {}

Link == /\ phase = "link"
        /\ archives[index] # {}
        /\ archives[index + 1] = {}
        /\ archives' = [archives EXCEPT ![index + 1] = archives[index]]
        /\ phase' = "unlink"
        /\ UNCHANGED <<active, index, retries, temporary>>

Unlink == /\ phase = "unlink"
          /\ archives[index] = archives[index + 1]
          /\ archives' = [archives EXCEPT ![index] = {}]
          /\ phase' = IF index = 1 THEN "install" ELSE "link"
          /\ index' = index - 1
          /\ UNCHANGED <<active, retries, temporary>>

Crash == /\ phase = "unlink"
         /\ retries < 2
         /\ phase' = "restart"
         /\ retries' = retries + 1
         /\ UNCHANGED <<active, archives, index, temporary>>

Restart == /\ phase = "restart"
           /\ archives[index] = archives[index + 1]
           /\ phase' = "unlink"
           /\ UNCHANGED <<active, archives, index, retries, temporary>>

Install == /\ phase = "install"
           /\ archives[1] = {}
           /\ archives' = [archives EXCEPT ![1] = {"old"}]
           /\ temporary' = {"old"}
           /\ phase' = "install-unlink"
           /\ UNCHANGED <<active, index, retries>>

CrashInstall == /\ phase = "install-unlink"
                /\ retries < 2
                /\ phase' = "restart-install"
                /\ retries' = retries + 1
                /\ UNCHANGED <<active, archives, index, temporary>>

RestartInstall == /\ phase = "restart-install"
                  /\ temporary = archives[1]
                  /\ phase' = "install-unlink"
                  /\ UNCHANGED <<active, archives, index, retries, temporary>>

UnlinkInstall == /\ phase = "install-unlink"
                 /\ temporary = archives[1]
                 /\ temporary' = {}
                 /\ phase' = "trim"
                 /\ UNCHANGED <<active, archives, index, retries>>

Trim == /\ phase = "trim"
        /\ active' = {"new"}
        /\ phase' = "done"
        /\ UNCHANGED <<archives, index, retries, temporary>>

Fail == /\ phase \in {"link", "unlink", "install", "install-unlink", "trim"}
        /\ phase' = "failed"
        /\ UNCHANGED <<active, archives, index, retries, temporary>>

Done == /\ phase \in {"done", "failed"}
        /\ UNCHANGED vars

Next == Link \/ Unlink \/ Crash \/ Restart \/ Install \/ CrashInstall \/ RestartInstall
        \/ UnlinkInstall \/ Trim \/ Fail \/ Done
Spec == Init /\ [][Next]_vars /\ WF_vars(Next)
NoLoss == {"old", "new", "first", "second"} \subseteq
          (active \cup temporary \cup UNION {archives[n] : n \in 1..Slots})
Terminates == <> (phase \in {"done", "failed"})
=============================================================================
