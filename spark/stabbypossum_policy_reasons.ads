--  What a user can hold a remote account guilty of, and what each guilt
--  costs.  The only place the weights live: change them here.
--
--  The weights follow one question, whether the harassment lives on
--  speed or on volume.  Speed gets a longer latency, volume a lower
--  maximum; where one message is enough to do harm, the maximum is 0.
with Stabbypossum_Remote_Policy; use Stabbypossum_Remote_Policy;

package Stabbypossum_Policy_Reasons
  with SPARK_Mode
is
   pragma Pure;

   type Reason is
     (Spam,
      Trolling,
      Advertisement,
      Propaganda,
      Harassment,
      Phishing,
      Illegal_Content,
      --  The ones below are never offered in the menu.  Block marks the
      --  rows converted from the old lists; the client ones are a block
      --  or a mute sent by a client app, a phone for instance.
      Block,
      --  What the old "hide boosts" became.
      Hide_Boosts,
      Client_Block,
      Client_Mute,
      Unanswered_Follow);

   subtype Menu_Reason is Reason range Spam .. Illegal_Content;

   Hour : constant := 60 * 60;
   Day  : constant := 24 * Hour;

   Weights : constant array (Reason) of Limit :=
     (Spam              => (10 * Day, 10, Per_Week),
      Trolling          => (96 * Hour, 3, Per_Day),
      Advertisement     => (3 * Day, 3, Per_Week),
      Propaganda        => (7 * Day, 1, Per_Day),
      Harassment        => (14 * Day, 1, Per_Week),
      Phishing          => (30 * Day, 0, Per_Day),
      Illegal_Content   => (30 * Day, 0, Per_Day),
      Block             => (30 * Day, 0, Per_Day),
      Hide_Boosts       => (15 * Day, 3, Per_Day),
      Client_Block      => (30 * Day, 0, Per_Day),
      Client_Mute       => (30 * Day, 0, Per_Day),
      Unanswered_Follow => (3 * Day, 3, Per_Day));

   --  The name a row is stored and shown with.
   function Name (Item : Reason) return String is
     (case Item is
        when Spam              => "spam",
        when Trolling          => "trolling",
        when Advertisement     => "advertisement",
        when Propaganda        => "propaganda",
        when Harassment        => "harassment",
        when Phishing          => "phishing",
        when Illegal_Content   => "illegal content",
        when Block             => "block",
        when Hide_Boosts       => "limited",
        when Client_Block      => "client block",
        when Client_Mute       => "client mute",
        when Unanswered_Follow => "unanswered follow");

end Stabbypossum_Policy_Reasons;
