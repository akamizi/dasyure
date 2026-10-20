package body Stabbypossum_Tarpit_Policy
  with SPARK_Mode
is

   --  (Dislikes + prior) over (all reactions + prior), in basis points.
   --  The prior is in the denominator as well as the numerator, which
   --  is the whole trick: with nothing observed it returns the base
   --  rate exactly, and as real reactions accumulate they drown it.
   function Shit (Standing : Sender_Standing) return Basis_Points is
      Observed : constant Natural := Standing.Likes + Standing.Dislikes;
      Total    : constant Positive := Observed + Prior_Weight;
      Numerator : constant Natural :=
        10_000 * Standing.Dislikes + Prior_Weight * Standing.Base_Rate;
   begin
      return Numerator / Total;
   end Shit;

   function Required_Voters (Standing : Sender_Standing) return Positive is
     (Natural'Min
        (3,
         Natural'Max
           (1, (Natural'Max (Standing.Local_Users, 1) + 3) / 4)));

   function Score_Applies (Standing : Sender_Standing) return Boolean is
     (Required_Voters (Standing) >= 2);

   function Breadth_Met (Standing : Sender_Standing) return Boolean is
     (Standing.Dislike_Voters >= Required_Voters (Standing));

   function Score_Delay_Seconds (Standing : Sender_Standing) return Natural is
      Score : constant Basis_Points := Shit (Standing);
   begin
      if Score <= Neutral_Basis_Points or else not Score_Applies (Standing)
      then
         return 0;
      end if;
      --  Widened on purpose: the term in seconds times half of ten
      --  thousand does not fit in the integer this runs on, and the
      --  answer does.
      return Natural
        (Long_Long_Integer (Max_Hold_Seconds)
         * Long_Long_Integer (Score - Neutral_Basis_Points)
         / Long_Long_Integer (Neutral_Basis_Points));
   end Score_Delay_Seconds;

   function Is_Tarpitted (Standing : Sender_Standing) return Boolean is
     (Standing.Instance_Is_Opaque
      or else (Score_Applies (Standing)
               and then Breadth_Met (Standing)
               and then Shit (Standing) > Neutral_Basis_Points));

   function Decide
     (Standing         : Sender_Standing;
      Held_For_Seconds : Natural) return Tarpit_Decision is
     (if not Is_Tarpitted (Standing) then Release_Now
      elsif Held_For_Seconds >= Max_Hold_Seconds then Release_Now
      else Hold_Again);

   function Next_Delay_Seconds
     (Standing         : Sender_Standing;
      Held_For_Seconds : Natural) return Natural
   is
      Remaining : constant Natural :=
        (if Held_For_Seconds >= Max_Hold_Seconds then 0
         else Max_Hold_Seconds - Held_For_Seconds);
      Earned : constant Natural :=
        Natural'Max
          ((if Standing.Instance_Is_Opaque
            then Opaque_Instance_Delay_Seconds else 0),
           Score_Delay_Seconds (Standing));
   begin
      if Decide (Standing, Held_For_Seconds) = Release_Now then
         return 0;
      end if;

      --  Never wait past the end of the term: the last hop is shortened
      --  so the message leaves when its time is up, not a penalty later.
      return Natural'Min (Earned, Remaining);
   end Next_Delay_Seconds;

end Stabbypossum_Tarpit_Policy;
