package body Stabbypossum_Spool_Move_Helpers
  with SPARK_Mode
is
   procedure Lemma_Rollback_Inverts_Rename is null;

   procedure Lemma_Rename_Changes_Place is null;

   function Next
     (At_Source : Seen;
      At_Target : Seen) return Next_Step is
   begin
      if At_Source = Present and then At_Target = Missing then
         return Settled_Not_Moved;
      elsif At_Target = Present and then At_Source = Missing then
         return Roll_Back;
      end if;
      return Look_Again;
   end Next;

   function Final
     (At_Source : Seen;
      At_Target : Seen) return Outcome is
   begin
      if At_Target = Present and then At_Source = Missing then
         return Moved;
      end if;
      return Not_Moved;
   end Final;
end Stabbypossum_Spool_Move_Helpers;
