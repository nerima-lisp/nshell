-------------------------- MODULE Suggestion --------------------------
EXTENDS Naturals

VARIABLES buffer, suffix, replacement, previous, generation, response
vars == <<buffer, suffix, replacement, previous, generation, response>>

Init == /\ buffer = "ECHO f"
        /\ suffix = "irst one"
        /\ replacement = "echo first one"
        /\ previous = "none"
        /\ generation = 0
        /\ response = [gen |-> 0, text |-> "none"]

Partial == /\ buffer = "ECHO f" /\ suffix = "irst one"
           /\ buffer' = "ECHO first" /\ suffix' = " one"
           /\ previous' = buffer
           /\ UNCHANGED <<replacement, generation, response>>

Accept == /\ suffix # ""
          /\ buffer' = IF replacement = "none"
                       THEN "other completion" ELSE replacement
          /\ suffix' = ""
          /\ replacement' = "none" /\ previous' = buffer
          /\ UNCHANGED <<generation, response>>

Edit == /\ generation < 2
        /\ buffer' = "other" /\ suffix' = ""
        /\ replacement' = "none" /\ previous' = buffer
        /\ generation' = generation + 1
        /\ UNCHANGED response

Complete == /\ buffer = "other" /\ suffix = ""
            /\ suffix' = " completion" /\ replacement' = "none"
            /\ UNCHANGED <<buffer, previous, generation, response>>

Answer == /\ buffer = "other" /\ response.text = "none"
          /\ response' = [gen |-> generation, text |-> buffer]
          /\ UNCHANGED <<buffer, suffix, replacement, previous, generation>>

Apply == /\ response.text # "none"
         /\ IF response.gen = generation /\ response.text = buffer
               THEN /\ suffix' = IF response.gen = 1 THEN " old" ELSE " new"
                    /\ replacement' = IF response.gen = 1
                                         THEN "other old" ELSE "other new"
               ELSE /\ UNCHANGED <<suffix, replacement>>
         /\ response' = [gen |-> 0, text |-> "none"]
         /\ UNCHANGED <<buffer, previous, generation>>

Undo == /\ previous # "none"
        /\ buffer' = previous /\ previous' = "none"
        /\ suffix' = "" /\ replacement' = "none"
        /\ UNCHANGED <<generation, response>>

Next == Partial \/ Accept \/ Edit \/ Complete \/ Answer \/ Apply \/ Undo
Spec == Init /\ [][Next]_vars /\ WF_vars(Accept)
Settles == <> (suffix = "")
Paired == replacement # "none" => suffix # ""
Matches == suffix = "" \/
  <<buffer, suffix, replacement>> \in {
    <<"ECHO f", "irst one", "echo first one">>,
    <<"ECHO first", " one", "echo first one">>,
    <<"other", " completion", "none">>} \/
  /\ buffer = "other"
  /\ IF generation = 1
        THEN /\ suffix = " old" /\ replacement = "other old"
        ELSE /\ suffix = " new" /\ replacement = "other new"
=============================================================================
