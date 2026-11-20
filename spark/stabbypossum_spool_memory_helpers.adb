package body Stabbypossum_Spool_Memory_Helpers
  with SPARK_Mode
is

   procedure Step (S : in out Slot; E : Event; Accepted : out Boolean) is
   begin
      Accepted := Allowed (S, E);
      if Accepted then
         S := Applied (S, E);
      end if;
   end Step;

   procedure Lemma_One_State (S : Slot) is null;

   procedure Lemma_Publish_Into_Tmp is null;

   procedure Lemma_Nothing_Moves_Into_Tmp is
   begin
      Lemma_Only_Tmp_Is_Initial;
   end Lemma_Nothing_Moves_Into_Tmp;

   procedure Lemma_Replay_Keeps_The_Lane is
   begin
      Lemma_A_Control_Keeps_Its_Lane;
   end Lemma_Replay_Keeps_The_Lane;

   procedure Lemma_Applied_Lines_Are_Allowed_Moves is null;

   procedure Fold
     (Events   : Event_List;
      Result   : out Slot;
      Refused  : out Natural)
   is
      Accepted : Boolean;
   begin
      Result := Empty_Slot;
      Refused := 0;
      for K in Events'Range loop
         pragma Loop_Invariant
           (Well_Formed (Result) and then Refused <= K - Events'First);
         Step (Result, Events (K), Accepted);
         if not Accepted then
            Refused := Refused + 1;
         end if;
      end loop;
   end Fold;

end Stabbypossum_Spool_Memory_Helpers;
