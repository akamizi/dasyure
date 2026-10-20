--  A spool control moves between folders by one rename, and the folder
--  it is in is its state.  This is the model of that move, proved:
--
--  * a file is in exactly one place, the source or the target;
--  * the rename puts it in the other place, and nothing else;
--  * the rollback is the rename's inverse: rename then roll back is
--    the place it started from;
--  * an unconfirmed rename is settled from what the disk shows, and the
--    answer is "moved" exactly when the file is in the target and not in
--    the source -- never "uncertain".
package Stabbypossum_Spool_Move_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Place is (In_Source, In_Target);

   --  Where the file is after the one rename of a transition.
   function Renamed (From : Place) return Place is
     (case From is
        when In_Source => In_Target,
        when In_Target => In_Source)
   with Global => null;

   --  The rollback: the same rename the other way.
   function Rolled_Back (From : Place) return Place is
     (case From is
        when In_Source => In_Target,
        when In_Target => In_Source)
   with Global => null;

   procedure Lemma_Rollback_Inverts_Rename
     with Ghost, Global => null,
       Post => (for all P in Place => Rolled_Back (Renamed (P)) = P);

   procedure Lemma_Rename_Changes_Place
     with Ghost, Global => null,
       Post => (for all P in Place => Renamed (P) /= P);

   --  What a probe of a path says.
   type Seen is (Present, Missing, Unknown);

   --  The two answers a move may give.
   type Outcome is (Moved, Not_Moved);

   --  What to do next after an unconfirmed rename, from the two probes.
   type Next_Step is (Settled_Not_Moved, Roll_Back, Look_Again);

   function Next
     (At_Source : Seen;
      At_Target : Seen) return Next_Step
   with
     Global => null,
     Post =>
       (if Next'Result = Settled_Not_Moved
        then At_Source = Present and then At_Target = Missing)
       and then
       (if Next'Result = Roll_Back
        then At_Target = Present and then At_Source = Missing)
       and then
       (if At_Source = Present and then At_Target = Missing
        then Next'Result = Settled_Not_Moved)
       and then
       (if At_Target = Present and then At_Source = Missing
        then Next'Result = Roll_Back);

   --  The final answer when the rollback could not be done: moved
   --  exactly when the file is in the target and not in the source.
   function Final
     (At_Source : Seen;
      At_Target : Seen) return Outcome
   with
     Global => null,
     Post =>
       (Final'Result = Moved) =
         (At_Target = Present and then At_Source = Missing);

end Stabbypossum_Spool_Move_Helpers;
