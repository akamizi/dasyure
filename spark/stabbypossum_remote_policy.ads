--  The one rule on a remote user or a remote instance: how long what
--  passes between us waits, and how many messages they may send us in
--  a window.  Block, mute and nuke are values of these two numbers, not
--  other mechanisms.  See doc/remote-policy.md.
package Stabbypossum_Remote_Policy
  with SPARK_Mode
is
   pragma Pure;

   --  The longest wait.  On an instance a maximum of 0 comes with it.
   Max_Latency_Seconds : constant := 30 * 24 * 60 * 60;
   subtype Latency_Seconds is Natural range 0 .. Max_Latency_Seconds;

   --  The highest maximum, which is also what "no limit" is written as.
   Max_Count : constant := 65_535;
   subtype Message_Count is Natural range 0 .. Max_Count;

   --  The window the maximum is counted over, ending now.
   type Period is (Per_Hour, Per_Day, Per_Week, Per_Month);

   function Period_Seconds (Per : Period) return Positive is
     (case Per is
        when Per_Hour  => 60 * 60,
        when Per_Day   => 24 * 60 * 60,
        when Per_Week  => 7 * 24 * 60 * 60,
        when Per_Month => 30 * 24 * 60 * 60);

   type Limit is record
      Latency : Latency_Seconds := 0;
      Maximum : Message_Count   := Max_Count;
      Per     : Period          := Per_Day;
   end record;

   --  What a resurrected row holds: no wait, and a maximum nobody reaches.
   No_Penalty : constant Limit :=
     (Latency => 0, Maximum => Max_Count, Per => Per_Day);

   --  Wide enough for a maximum times the seconds of a month.
   type Wide is range 0 .. 2 ** 48;

   --  A lets fewer messages through than B over the same time.
   function Rate_Below (A, B : Limit) return Boolean is
     (Wide (A.Maximum) * Wide (Period_Seconds (B.Per))
        < Wide (B.Maximum) * Wide (Period_Seconds (A.Per)));

   --  Two rules on one message: each number on its own, the harsher wins.
   function Harsher (A, B : Limit) return Limit
     with
       Global => null,
       Post =>
         Harsher'Result.Latency = Natural'Max (A.Latency, B.Latency)
         and then
           (if Rate_Below (A, B)
            then Harsher'Result.Maximum = A.Maximum
                 and then Harsher'Result.Per = A.Per
            else Harsher'Result.Maximum = B.Maximum
                 and then Harsher'Result.Per = B.Per)
         and then not Rate_Below (A, Harsher'Result)
         and then not Rate_Below (B, Harsher'Result);

   --  On an instance, a maximum of 0 and the longest wait go together.
   function For_Instance (Rule : Limit) return Limit
     with
       Global => null,
       Post =>
         (if Rule.Maximum = 0
          then For_Instance'Result =
                 (Latency => Max_Latency_Seconds, Maximum => 0,
                  Per => Rule.Per)
          else For_Instance'Result = Rule);

   --  A maximum of 0 is a block: the follows between the two sides go.
   function Is_Block (Rule : Limit) return Boolean is (Rule.Maximum = 0);

   --  Received is how many messages from them arrived in the window;
   --  one more would be over the maximum, and goes to terminal.
   function Over_Maximum (Rule : Limit; Received : Natural) return Boolean
     with
       Global => null,
       Post => Over_Maximum'Result = (Received >= Rule.Maximum);

end Stabbypossum_Remote_Policy;
