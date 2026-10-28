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

   --  How long a payload may wait in rate once its latency is over,
   --  unless the rule says otherwise: a day, or nothing when nothing
   --  passes anyway.
   Default_Expiry_Seconds : constant := 24 * 60 * 60;

   function Default_Expiry (Maximum : Message_Count) return Latency_Seconds
   is (if Maximum = 0 then 0 else Default_Expiry_Seconds);

   type Limit is record
      Latency : Latency_Seconds := 0;
      Maximum : Message_Count   := Max_Count;
      Per     : Period          := Per_Day;
      --  The longest wait in rate, after the latency.  Past it the
      --  payload has expired and goes to terminal.
      Expiry  : Latency_Seconds := Default_Expiry_Seconds;
   end record;

   --  What a resurrected row holds: no wait, and a maximum nobody reaches.
   No_Penalty : constant Limit :=
     (Latency => 0, Maximum => Max_Count, Per => Per_Day,
      Expiry => Default_Expiry_Seconds);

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
         and then Harsher'Result.Expiry = Natural'Min (A.Expiry, B.Expiry)
         and then
           (if Rate_Below (A, B)
            then Harsher'Result.Maximum = A.Maximum
                 and then Harsher'Result.Per = A.Per
            else Harsher'Result.Maximum = B.Maximum
                 and then Harsher'Result.Per = B.Per)
         and then not Rate_Below (A, Harsher'Result)
         and then not Rate_Below (B, Harsher'Result);

   --  A maximum of 0 is a block: the follows between the two sides go.
   function Is_Block (Rule : Limit) return Boolean is (Rule.Maximum = 0);

   --  The row on the instance and the reader's row on the account, when
   --  a message falls under both: the instance's numbers hold, but a
   --  block on the account always does.
   function Prevailing
     (Has_Instance : Boolean;
      Instance     : Limit;
      Has_Account  : Boolean;
      Account      : Limit) return Limit
     with
       Global => null,
       Post =>
         Prevailing'Result =
           (if Has_Instance and then Has_Account and then Is_Block (Account)
            then Harsher (Instance, Account)
            elsif Has_Instance then Instance
            elsif Has_Account then Account
            else No_Penalty)
         and then
           (if Has_Account and then Is_Block (Account)
            then Is_Block (Prevailing'Result));

   --  On an instance, a maximum of 0 and the longest wait go together.
   function For_Instance (Rule : Limit) return Limit
     with
       Global => null,
       Post =>
         (if Rule.Maximum = 0
          then For_Instance'Result =
                 (Latency => Max_Latency_Seconds, Maximum => 0,
                  Per => Rule.Per, Expiry => 0)
          else For_Instance'Result = Rule);

   --  Received is how many messages from them arrived in the window;
   --  one more would be over the maximum, and goes to terminal.
   function Over_Maximum (Rule : Limit; Received : Natural) return Boolean
     with
       Global => null,
       Post => Over_Maximum'Result = (Received >= Rule.Maximum);

   --  Follow, Undo of a Follow, Accept, Reject: the social graph waits
   --  in no queue, in either direction.
   function Is_Social_Graph
     (Activity_Type, Object_Type : String) return Boolean
   is
     (Activity_Type = "Follow"
      or else Activity_Type = "Accept"
      or else Activity_Type = "Reject"
      or else (Activity_Type = "Undo" and then Object_Type = "Follow"));

   type Gate_Action is (Pass, Hold, Queue_For_Rate, Stop);

   --  What validation does with a cleaned payload.  Waited is how long
   --  it has been in the spool; Counted is true when rate has already
   --  counted it, so its place in the window is taken.  The rules are
   --  the same both ways, for what comes to us and for what we send: a
   --  maximum of 0 lets nothing through, the social graph included, and
   --  the maximum counts in each direction.
   --
   --  The maximum is asked first, the latency after: a payload goes to
   --  rate as it arrives, is counted there if its window has room, and
   --  only then waits out its latency in tarpit.  The other way round
   --  held weeks of messages that rate would throw away once it saw
   --  them.  A payload rate has counted passes when its latency is over,
   --  and is not counted again; a block that came while it waited still
   --  stops it.
   function At_Validation
     (Rule    : Limit;
      Social  : Boolean;
      Waited  : Natural;
      Counted : Boolean) return Gate_Action
     with
       Global => null,
       Post =>
         At_Validation'Result =
           (if Is_Block (Rule) then Stop
            elsif Social then Pass
            elsif Counted then (if Waited < Rule.Latency then Hold else Pass)
            elsif Rule.Maximum < Max_Count then Queue_For_Rate
            elsif Waited < Rule.Latency then Hold
            else Pass)
         --  Nothing is counted twice, and nothing under a maximum passes
         --  uncounted.
         and then (if Counted then At_Validation'Result /= Queue_For_Rate)
         and then
           (if not Counted and then not Social and then not Is_Block (Rule)
              and then Rule.Maximum < Max_Count
            then At_Validation'Result = Queue_For_Rate);

   --  What rate does with a payload whose hour has come.  In_Rate is how
   --  long it has waited in rate for room: past the rule's expiry it
   --  goes to terminal.  Over is true when any rule on it has no room
   --  left in its window.  Pass counts it; its latency, if any is left,
   --  it waits out after, in tarpit.
   function At_Rate
     (Rule    : Limit;
      In_Rate : Natural;
      Over    : Boolean) return Gate_Action
     with
       Global => null,
       Post =>
         At_Rate'Result =
           (if Is_Block (Rule) then Stop
            elsif In_Rate >= Rule.Expiry then Stop
            elsif Over then Hold
            else Pass);

end Stabbypossum_Remote_Policy;
