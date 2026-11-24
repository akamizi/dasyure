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

   --  What a row stores and the code knows a built-in flag by: fixed,
   --  the same on every server.  The name is only what a person reads.
   function Id (Item : Reason) return String is
     (case Item is
        when Spam            => "48ddec00-90dd-423a-8f77-72c27def0809",
        when Trolling        => "8be4ddbb-a298-40bd-84a7-cf1db6825d86",
        when Advertisement   => "42c10175-2424-4e9c-9b8f-8b55aa75e399",
        when Propaganda      => "e7e6dcd1-c049-4986-b55f-42fa39449e98",
        when Harassment      => "94565d9a-5bfc-4bf6-8ce4-b8502441dcb1",
        when Phishing        => "72df0fb3-5aae-4320-ad4d-141e31d15f57",
        when Illegal_Content => "ffc327af-b5e6-4758-b730-e206ca0b0700",
        when Antisocial      => "267419a9-7bd4-4d56-9487-d028c1748542",
        when Boost_Spam      => "8beab8fd-b769-437f-933c-135dc347d5b4",
        when Client_Block    => "812b0352-a7d3-484f-b314-ef17dbfcc942",
        when Client_Mute     => "b8b25e2e-9bba-4221-a850-b401e23ebfcc",
        when Unresponsive    => "1e45c2d3-f4e4-4630-82d0-ddd62a63a77b",
        when Not_ActivityPub => "b94d80d4-e266-4553-a198-2742b07b8f45",
        when Malformed_ActivityPub => "3f5e3233-14ba-4b93-a9c7-604c4421b09b",
        when Missing_Host    => "b62f3aa8-e0de-4441-ae99-ca01553140e8");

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
