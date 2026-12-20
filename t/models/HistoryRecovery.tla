------------------------ MODULE HistoryRecovery ------------------------
EXTENDS Naturals, FiniteSets

CONSTANT Slots
VARIABLES source, backups, phase, selected
vars == <<source, backups, phase, selected>>

Init == /\ source = "damaged"
        /\ backups = [n \in 1..Slots |-> IF n = 1 THEN "existing" ELSE "free"]
        /\ phase = "start"
        /\ selected = 0

Reserve == /\ phase = "start"
           /\ \E n \in 1..Slots:
                /\ backups[n] = "free"
                /\ backups' = [backups EXCEPT ![n] = "partial"]
                /\ selected' = n
           /\ phase' = "copying"
           /\ UNCHANGED source

Copy == /\ phase = "copying"
        /\ backups' = [backups EXCEPT ![selected] = "original"]
        /\ phase' = "ready"
        /\ UNCHANGED <<source, selected>>

Publish == /\ phase = "ready"
           /\ source' = "recovered"
           /\ phase' = "done"
           /\ UNCHANGED <<backups, selected>>

Crash == /\ phase \in {"copying", "ready"}
         /\ phase' = "start"
         /\ selected' = 0
         /\ UNCHANGED <<source, backups>>

Exhaust == /\ phase = "start"
           /\ \A n \in 1..Slots: backups[n] # "free"
           /\ phase' = "failed"
           /\ UNCHANGED <<source, backups, selected>>

Done == /\ phase \in {"done", "failed"}
        /\ UNCHANGED vars

Next == Reserve \/ Copy \/ Publish \/ Crash \/ Exhaust \/ Done
Spec == Init /\ [][Next]_vars /\ WF_vars(Next)
NoLoss == source = "damaged" \/ \E n \in 1..Slots: backups[n] = "original"
NoOverwrite == backups[1] = "existing"
Terminates == <> (phase \in {"done", "failed"})
=============================================================================
