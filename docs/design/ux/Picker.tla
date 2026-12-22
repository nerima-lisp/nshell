---- MODULE Picker ----
EXTENDS Naturals
VARIABLES view, line, cwd, event
vars == <<view,line,cwd,event>>
Init == view = "edit" /\ line = 0 /\ cwd = 0 /\ event = "idle"
Step(v,l,d,e) == view' = v /\ line' = l /\ cwd' = d /\ event' = e
Next == CASE view = "edit" -> \/ Step("history",0,cwd,"start")
                               \/ Step("repo",0,cwd,"start")
                               \/ Step("edit",0,cwd,"execute")
             [] OTHER -> \/ Step("edit",0,cwd,"cancel")
                         \/ Step(view,line,cwd,"move")
                         \/ (view = "history" /\ Step("edit",1,cwd,"accept"))
                         \/ (view = "repo" /\ Step("tree",0,cwd,"bare"))
                         \/ (view \in {"repo","tree"} /\ Step("edit",0,1,"cd"))
Inv == /\ (event = "execute" => view = "edit")
       /\ (line = 1 => event = "accept")
       /\ (event = "cancel" => view = "edit" /\ line = 0)
Safe == [][(event' = "execute" => view = "edit") /\ (cwd' # cwd => event' = "cd") /\ (view # "edit" => ENABLED Step("edit",0,cwd,"cancel"))]_vars
====
