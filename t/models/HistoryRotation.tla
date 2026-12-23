------------------------ MODULE HistoryRotation ------------------------
EXTENDS Naturals, FiniteSets

CONSTANT Slots
VARIABLES active, archives, snapshot, phase, ready, committed, retries
vars == <<active, archives, snapshot, phase, ready, committed, retries>>

Init == /\ active = {"old", "new"}
        /\ archives = [n \in 1..Slots |->
             IF n = 1 THEN {"first"} ELSE IF n = 2 THEN {"second"} ELSE {}]
        /\ snapshot = [n \in 1..Slots |-> {}]
        /\ phase = "prepare"
        /\ ready = FALSE
        /\ committed = FALSE
        /\ retries = 0

Prepare == /\ phase = "prepare"
           /\ snapshot' = archives
           /\ phase' = "publish"
           /\ UNCHANGED <<active, archives, ready, committed, retries>>

Publish == /\ phase = "publish"
           /\ ready' = TRUE
           /\ phase' = "shift2"
           /\ UNCHANGED <<active, archives, snapshot, committed, retries>>

Shift2 == /\ phase = "shift2"
          /\ archives' = [archives EXCEPT ![3] = snapshot[2]]
          /\ phase' = "shift1"
          /\ UNCHANGED <<active, snapshot, ready, committed, retries>>

Shift1 == /\ phase = "shift1"
          /\ archives' = [archives EXCEPT ![2] = snapshot[1]]
          /\ phase' = "install"
          /\ UNCHANGED <<active, snapshot, ready, committed, retries>>

Install == /\ phase = "install"
           /\ archives' = [archives EXCEPT ![1] = {"old"}]
           /\ phase' = "trim"
           /\ UNCHANGED <<active, snapshot, ready, committed, retries>>

Trim == /\ phase = "trim"
        /\ active' = {"new"}
        /\ phase' = "commit"
        /\ UNCHANGED <<archives, snapshot, ready, committed, retries>>

Commit == /\ phase = "commit"
          /\ committed' = TRUE
          /\ phase' = "cleanup"
          /\ UNCHANGED <<active, archives, snapshot, ready, retries>>

Cleanup == /\ phase = "cleanup"
           /\ snapshot' = [n \in 1..Slots |-> {}]
           /\ phase' = "done"
           /\ UNCHANGED <<active, archives, ready, committed, retries>>

Crash == /\ phase # "done"
         /\ retries < 2
         /\ phase' = IF committed THEN "cleanup" ELSE IF ready THEN "shift2" ELSE "prepare"
         /\ retries' = retries + 1
         /\ UNCHANGED <<active, archives, snapshot, ready, committed>>

Done == /\ phase = "done" /\ UNCHANGED vars
Next == Prepare \/ Publish \/ Shift2 \/ Shift1 \/ Install \/ Trim \/ Commit \/ Cleanup \/ Crash \/ Done
Spec == Init /\ [][Next]_vars /\ WF_vars(Next)
NoLoss == {"old", "new", "first", "second"} \subseteq
          (active \cup (UNION {archives[n] : n \in 1..Slots}) \cup
           IF ready /\ ~committed THEN (UNION {snapshot[n] : n \in 1..Slots}) \cup {"old", "new"} ELSE {})
Idempotent == phase = "done" => /\ active = {"new"}
                                   /\ archives[1] = {"old"}
                                   /\ archives[2] = {"first"}
                                   /\ archives[3] = {"second"}
                                   /\ archives[4] = {}
Terminates == <> (phase = "done")
=============================================================================
