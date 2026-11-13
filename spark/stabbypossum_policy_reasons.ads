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
      --  The rows converted from the old block lists, and the ones the
      --  code writes when a remote account turns us away.
      Antisocial,
      --  What the old "hide boosts" became.
      Boost_Spam,
      --  A block or a mute sent by a client app, a phone for instance.
      Client_Block,
      Client_Mute,
      --  An account that leaves our Follow unanswered, or an instance
      --  whose probe failed.
      Unresponsive,
      --  An instance with neither an instance actor nor an admin to name
      --  in a report, or one whose every answer is not ActivityPub: it
      --  does not speak ActivityPub as it should.
      Not_ActivityPub,
      --  An instance that speaks ActivityPub only now and then: one in
      --  development, or a domain that changed hands.  Slow and rare
      --  until somebody removes the row.
      Malformed_ActivityPub,
      --  An instance that has not answered at all for days: no name, no
      --  route, no connection.  Nothing is sent to it or asked of it until
      --  somebody removes the row; it is no penalty, so what it sends
      --  passes and no follow is ended.
      Missing_Host);

   Hour : constant := 60 * 60;
   Day  : constant := 24 * Hour;

   --  The last number is how long a payload may wait in rate after its
   --  latency: a day, or nothing where nothing passes anyway.
   Weights : constant array (Reason) of Limit :=
     (Spam            => (10 * Day, 10, Per_Week, Day),
      Trolling        => (96 * Hour, 3, Per_Day, Day),
      Advertisement   => (3 * Day, 3, Per_Week, Day),
      Propaganda      => (7 * Day, 1, Per_Day, Day),
      Harassment      => (14 * Day, 1, Per_Week, Day),
      Phishing        => (30 * Day, 0, Per_Day, 0),
      Illegal_Content => (30 * Day, 0, Per_Day, 0),
      Antisocial      => (30 * Day, 0, Per_Day, 0),
      Boost_Spam      => (15 * Day, 3, Per_Day, Day),
      Client_Block    => (30 * Day, 0, Per_Day, 0),
      Client_Mute     => (30 * Day, 0, Per_Day, 0),
      Unresponsive    => (7 * Day, 10, Per_Day, Day),
      Not_ActivityPub => (30 * Day, 0, Per_Day, 0),
      Malformed_ActivityPub => (20 * Day, 1, Per_Week, Day),
      --  No penalty, as No_Penalty: the row only marks the host missing.
      Missing_Host    => (0, Max_Count, Per_Day, Default_Expiry_Seconds));

   --  The name a row is stored and shown with.
   function Name (Item : Reason) return String is
     (case Item is
        when Spam            => "Spam",
        when Trolling        => "Trolling",
        when Advertisement   => "Advertisement",
        when Propaganda      => "Propaganda",
        when Harassment      => "Harassment",
        when Phishing        => "Phishing",
        when Illegal_Content => "Illegal Content",
        when Antisocial      => "Antisocial",
        when Boost_Spam      => "Boost Spam",
        when Client_Block    => "Client Block",
        when Client_Mute     => "Client Mute",
        when Unresponsive    => "Unresponsive",
        when Not_ActivityPub => "Not ActivityPub",
        when Malformed_ActivityPub => "Malformed ActivityPub",
        when Missing_Host => "Missing Host");

   --  The name rows were stored with until 2026-10-22.
   function Old_Name (Item : Reason) return String is
     (case Item is
        when Spam            => "spam",
        when Trolling        => "trolling",
        when Advertisement   => "advertisement",
        when Propaganda      => "propaganda",
        when Harassment      => "harassment",
        when Phishing        => "phishing",
        when Illegal_Content => "illegal content",
        when Antisocial      => "block",
        when Boost_Spam      => "limited",
        when Client_Block    => "client block",
        when Client_Mute     => "client mute",
        when Unresponsive    => "unanswered follow",
        when Not_ActivityPub => "not activitypub",
        --  Made after the rename: it never had another name.
        when Malformed_ActivityPub => "Malformed ActivityPub",
        when Missing_Host => "Missing Host");

   --  The names rows were stored with until 2026-10-22, still read with
   --  the new one.  Unresponsive also takes in the failed probe, a flag
   --  of its own for a few hours.
   function Is_Old_Name (Item : Reason; Text : String) return Boolean is
     (Text = Old_Name (Item)
      or else (Item = Unresponsive
               and then (Text = "probe failed" or else Text = "Probe Failed")));

end Stabbypossum_Policy_Reasons;
