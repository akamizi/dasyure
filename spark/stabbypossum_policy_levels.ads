--  The five flags (doc/flags-five-levels.md): the only weights a row can
--  carry, the same for everybody, never changed.  Direct is the default.
with Stabbypossum_Remote_Policy; use Stabbypossum_Remote_Policy;

package Stabbypossum_Policy_Levels
  with SPARK_Mode
is
   pragma Pure;

   --  From the lightest to the harshest.
   type Level is (Direct, Fast, Chill, Slow, None);

   Hour : constant := 60 * 60;
   Day  : constant := 24 * Hour;

   Weights : constant array (Level) of Limit :=
     --  Direct is No_Penalty, written out: a Pure package takes only
     --  static values.
     (Direct => (Latency => 0, Maximum => Max_Count, Per => Per_Day,
                 Expiry => Default_Expiry_Seconds),
      Fast   => (Latency => Hour,    Maximum => 2,  Per => Per_Hour,
                 Expiry => Hour),
      Chill  => (Latency => Day,     Maximum => 3,  Per => Per_Day,
                 Expiry => Day),
      Slow   => (Latency => 3 * Day, Maximum => 10, Per => Per_Week,
                 Expiry => 3 * Day),
      None   => (Latency => 30 * Day, Maximum => 0, Per => Per_Month,
                 Expiry => 0));

   function Name (Item : Level) return String is
     (case Item is
        when Direct => "Direct",
        when Fast   => "Fast",
        when Chill  => "Chill",
        when Slow   => "Slow",
        when None   => "None");

   --  A flag by its name, ASCII letters in any case.
   procedure Parse (Text : String; Item : out Level; Found : out Boolean)
     with Global => null;

   --  The flag nearest to Rule: the latency first, then the maximum per
   --  day; on a tie, the harsher.  A maximum of 0 is None.
   function Nearest (Rule : Limit) return Level
     with Global => null,
          Post => (if Rule.Maximum = 0 then Nearest'Result = None);

end Stabbypossum_Policy_Levels;
