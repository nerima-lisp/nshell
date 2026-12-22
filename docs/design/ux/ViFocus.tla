---- MODULE ViFocus ----
EXTENDS Naturals
VARIABLES mode, panel, anchor, saved, event
vars == <<mode,panel,anchor,saved,event>>
Edit == {"I","N","V","R"}
Init == mode="I" /\ panel="off" /\ anchor=0 /\ saved=0 /\ event="start"
Step(m,p,a,s,e) == mode'=m /\ panel'=p /\ anchor'=a /\ saved'=s /\ event'=e
Go(m) == Step(m,"off",0,0,"mode")
Restore == Step(mode,"off",saved,0,"cancel")
Next == CASE panel="off" ->
              \/ Go("N")
              \/ (mode \in {"V","N"} /\ Go("I"))
              \/ (mode="N" /\ Go("R"))
              \/ (mode \in {"N","V"} /\ \E i \in 1..2: Step("V","off",i,0,"select"))
              \/ (mode \in {"I","N"} /\ Step(mode,"history",0,0,"history"))
              \/ (mode#"R" /\ Step(mode,"list",anchor,anchor,"tab"))
          [] OTHER ->
              \/ Restore
              \/ (panel="list" /\ Step(mode,"filter",anchor,saved,"filter"))
              \/ (panel="filter" /\ Step(mode,"list",saved,saved,"back"))
              \/ (panel="history" /\ Go("I"))
Inv == /\ mode \in Edit /\ (mode="V" <=> anchor#0)
       /\ (panel#"off" => saved=anchor /\ ENABLED Restore)
       /\ (panel="history" => mode \in {"I","N"})
Safe == [][(event'="cancel" => mode'=mode /\ anchor'=saved /\ panel'="off")
           /\ (event'="back" => mode'=mode /\ panel'="list" /\ anchor'=saved)]_vars
====
