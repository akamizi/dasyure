--  Whether a remote instance speaks ActivityPub as it should, from what
--  it answered to the requests a well-formed server must answer: an
--  actor's document, an object it pointed us to, a delivery to an inbox.
--  The answers that say nothing about the protocol -- a timeout, a busy
--  or broken server, an authorized fetch refusing us, a deleted post --
--  are not counted.
package Stabbypossum_Protocol_Health_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Outcome is (Neutral, Good, Bad);

   --  A fetch: a 2xx is good when its body is an ActivityPub document,
   --  bad when it is anything else.  No other status counts.
   function Fetch_Outcome (Status : Integer; Garbage : Boolean) return Outcome is
     (if Status in 200 .. 299 then (if Garbage then Bad else Good)
      else Neutral);

   --  A delivery: taken is good; an inbox that is not there, or takes no
   --  POST, is bad.  A refusal of the message itself (400, 401, 403,
   --  422) is the remote speaking the protocol, and does not count.
   function Delivery_Outcome (Status : Integer) return Outcome is
     (if Status in 200 .. 299 then Good
      elsif Status in 404 | 405 | 410 then Bad
      else Neutral);

   --  The outcomes of the last Window_Days, judged once there are at
   --  least Min_Outcomes of them on at least Min_Days different days.
   Window_Days  : constant := 7;
   Min_Outcomes : constant := 30;
   Min_Days     : constant := 3;

   --  Bounds Good + Bad and Bad * 10 below.
   subtype Count is Natural range 0 .. 1_000_000;

   type Class is (Undecided, Healthy, Malformed, Not_ActivityPub);

   --  Never good: not ActivityPub.  More than one in ten bad: malformed.
   function Classify (Good, Bad : Count; Days : Natural) return Class is
     (if Good + Bad < Min_Outcomes or else Days < Min_Days then Undecided
      elsif Good = 0 then Not_ActivityPub
      elsif Bad * 10 > Good + Bad then Malformed
      else Healthy);

end Stabbypossum_Protocol_Health_Helpers;
