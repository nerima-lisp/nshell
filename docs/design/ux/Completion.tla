---- MODULE Completion ----
EXTENDS Naturals
VARIABLES mode, count, sel, line, event, saved
vars == <<mode,count,sel,line,event,saved>>
Step(m,n,i,l,e,b) == mode'=m /\ count'=n /\ sel'=i /\ line'=l /\ event'=e /\ saved'=b
Init == mode="edit" /\ count=0 /\ sel=0 /\ line=0 /\ event="init" /\ saved=0
Close(l,e) == Step("edit",0,0,l,e,0)
Cancel == Close(0,"esc")
Back == IF mode="search" THEN Step("list",2,saved,saved,"back",0) ELSE Close(0,"back")
Next == CASE mode="edit" -> Step("list",2,0,0,"tab",0) \/ Close(0,"run") \/ Close(0,"history")
          [] OTHER -> \/ Cancel
                      \/ Back
                      \/ (count>0 /\ LET i == (sel % count)+1 IN Step(mode,count,i,i,"tab",saved))
                      \/ (\E n \in 0..2: LET i == IF n=0 THEN 0 ELSE 1 IN Step("search",n,i,i,"filter",IF mode="list" THEN sel ELSE saved))
                      \/ (IF sel>0 THEN Close(sel,"accept") ELSE IF mode="search" THEN Close(3,"typed") ELSE Close(0,"run"))
Inv == /\ sel<=count /\ (mode="search" => (count=0 <=> sel=0))
       /\ (event="esc" => line=0 /\ mode="edit")
       /\ (mode#"edit" => line=sel /\ ENABLED Cancel /\ ENABLED Back)
Safe == [][(event'="run" => mode#"search" /\ sel=0)
       /\ (event'="accept" => sel>0 /\ line'=sel)
       /\ (event'="history" => mode="edit")
       /\ (event'="back" => IF mode="search" THEN mode'="list" /\ sel'=saved /\ count'=2 ELSE mode'="edit" /\ line'=0)]_vars
====
