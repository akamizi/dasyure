package body Stabbypossum_Policy_Levels
  with SPARK_Mode
is

   function Lower (C : Character) return Character is
     (if C in 'A' .. 'Z'
      then Character'Val (Character'Pos (C) + 32) else C);

   procedure Parse (Text : String; Item : out Level; Found : out Boolean) is
   begin
      Item := Direct;
      Found := False;
      for Candidate in Level loop
         declare
            Want : constant String := Name (Candidate);
            Same : Boolean := Text'Length = Want'Length;
         begin
            if Same then
               for K in 0 .. Want'Length - 1 loop
                  if Lower (Text (Text'First + K))
                    /= Lower (Want (Want'First + K))
                  then
                     Same := False;
                  end if;
               end loop;
            end if;
            if Same then
               Item := Candidate;
               Found := True;
               return;
            end if;
         end;
      end loop;
   end Parse;

   --  The maximum on one scale for every period: per 5040 hours, which
   --  hours, days, weeks and 30-day months all divide.
   function Scaled (Rule : Limit) return Natural is
     (Rule.Maximum
      * (case Rule.Per is
           when Per_Hour  => 5040,
           when Per_Day   => 210,
           when Per_Week  => 30,
           when Per_Month => 7));

   function Distance (A, B : Natural) return Natural is
     (if A >= B then A - B else B - A);

   function Nearest (Rule : Limit) return Level is
      Best : Level := Direct;
      Best_Latency : Natural := Natural'Last;
      Best_Count   : Natural := Natural'Last;
   begin
      if Rule.Maximum = 0 then
         return None;
      end if;
      --  From the lightest up, a level as near replaces the one before:
      --  on a tie the harsher wins.  None takes no message at all and is
      --  not near anything that lets one through.
      for Candidate in Direct .. Slow loop
         declare
            L : constant Natural :=
              Distance (Rule.Latency, Weights (Candidate).Latency);
            C : constant Natural :=
              Distance (Scaled (Rule), Scaled (Weights (Candidate)));
         begin
            if L < Best_Latency
              or else (L = Best_Latency and then C <= Best_Count)
            then
               Best := Candidate;
               Best_Latency := L;
               Best_Count := C;
            end if;
         end;
      end loop;
      return Best;
   end Nearest;

end Stabbypossum_Policy_Levels;
