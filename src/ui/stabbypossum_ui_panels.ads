--  The administrative pages, declared once.
--
--  Everything that is configuration rather than reading lives behind
--  one gear, on one black sidebar, one window per subject -- the shape
--  Wortwerk's admin has.  Before this there were two destinations,
--  People and Settings, and Settings split again into Advanced, which
--  is how it became impossible to say where a new page should go.
--
--  This table is the answer to that question.  It says what exists,
--  what each one is called, which icon it wears, and whether it is the
--  instance administrator's business.  The sidebar is rendered from
--  it, the router resolves against it, and the permission check reads
--  the same column -- so a page cannot appear in a menu that no route
--  serves, and cannot be hidden from the menu while still answering to
--  anybody who types the address.
--
--  Adding a page is a row here and a renderer.  Removing one is
--  deleting both.  That is the whole point of the file.
--
--  The subjects are not invented.  The settings form already carried
--  them as headings, each in its own panel div, and "Advanced" was
--  never a page -- it was a CSS class that hid half of them.  These
--  rows are those headings, promoted to addresses.
package Stabbypossum_UI_Panels is

   type Panel is
     (Instance,      --  the landing page: about, contact, the public face
      Profile,       --  who this account is: name, bio, avatar, header
      Publishing,    --  how posts behave by default
      Account,       --  what kind of account this is
      Followers_Policy, --  who is allowed to follow, and on what terms
      Location,      --  the coordinates posts may carry
      Notifications, --  mail, telegram, ntfy, webhook
      Retention,     --  how long posts are kept
      Display,       --  language and time zone of this interface
      Languages,     --  what is written here, and what is not read
      Alias,         --  the other names this account answers to
      Identity,      --  how this account proves it is itself: the
                     --  password and the signing key, which are one
                     --  question asked twice
      Account_Lists, --  the account lists, taken away and brought back
      Groups,        --  remote communities this account takes part in
      Remote_Users,  --  this account's rules on remote accounts
      Remote_Instances, --  the instance's rules on remote instances
      Flags,         --  the five flags and their numbers, to read
      Users,         --  the accounts on this instance: add, and remove
      SMTP,          --  the mail account this instance sends through
      Following,     --  who this account follows, and how to follow more
      Followers,     --  who follows it
      Feeds,         --  RSS and Atom sources, which are not people
      Stats);        --  how the instance is doing, at a glance
   --  Instance leads because it is the page a visitor sees, and it was
   --  buried behind a button inside Advanced.  It is also the only one
   --  the reader may not be allowed to open, so for everybody but the
   --  administrator the list simply starts at Profile.

   type Panel_Entry is record
      Slug  : access constant String;
      Label : access constant String;
      Icon  : access constant String;
      --  True where the page is about the instance rather than about
      --  the person reading it.  Consulted twice: once to leave the
      --  item out of the sidebar, once to refuse the route.  Hiding a
      --  link is not closing a door.
      Admin_Only : Boolean;
   end record;

   S_Profile       : aliased constant String := "profile";
   S_Publishing    : aliased constant String := "publishing";
   S_Notifications : aliased constant String := "notifications";
   S_Account       : aliased constant String := "account";
   S_Followers_P   : aliased constant String := "who-may-follow";
   S_Location      : aliased constant String := "location";
   S_Retention     : aliased constant String := "retention";
   S_Display       : aliased constant String := "interface";
   S_Languages     : aliased constant String := "languages";
   S_Alias         : aliased constant String := "alias";
   S_Identity      : aliased constant String := "identity";
   S_Instance      : aliased constant String := "instance";
   S_Account_Lists : aliased constant String := "import-export";
   S_Groups        : aliased constant String := "groups";
   S_Remote_Users  : aliased constant String := "remote-users";
   S_Remote_Inst   : aliased constant String := "remote-instances";
   S_Flags         : aliased constant String := "flags";
   S_Users         : aliased constant String := "users";
   S_SMTP          : aliased constant String := "smtp";
   S_Following     : aliased constant String := "following";
   S_Followers     : aliased constant String := "followers";
   S_Feeds         : aliased constant String := "feeds";
   S_Stats         : aliased constant String := "stats";

   L_Profile       : aliased constant String := "Profile";
   L_Publishing    : aliased constant String := "Publishing";
   L_Notifications : aliased constant String := "Notifications";
   L_Account       : aliased constant String := "This account";
   L_Followers_P   : aliased constant String := "Who may follow";
   L_Location      : aliased constant String := "Location";
   L_Retention     : aliased constant String := "Retention";
   L_Display       : aliased constant String := "Interface";
   L_Languages     : aliased constant String := "Languages";
   L_Alias         : aliased constant String := "Alias";
   L_Identity      : aliased constant String := "Identity";
   L_Instance      : aliased constant String := "Landing page";
   L_Account_Lists : aliased constant String := "Import / export";
   L_Groups        : aliased constant String := "Groups";
   L_Remote_Users  : aliased constant String := "Remote users";
   L_Remote_Inst   : aliased constant String := "Remote instances";
   L_Flags         : aliased constant String := "Flags";
   L_Users         : aliased constant String := "Users";
   L_SMTP          : aliased constant String := "Smtp";
   L_Following     : aliased constant String := "Following";
   L_Followers     : aliased constant String := "Followers";
   L_Feeds         : aliased constant String := "Feeds";
   L_Stats         : aliased constant String := "Stats";

   I_Profile       : aliased constant String := "user outline";
   I_Publishing    : aliased constant String := "paper plane outline";
   I_Notifications : aliased constant String := "bell outline";
   I_Account       : aliased constant String := "user secret";
   I_Followers_P   : aliased constant String := "user plus";
   I_Location      : aliased constant String := "map marker alternate";
   I_Retention     : aliased constant String := "calendar alternate outline";
   I_Display       : aliased constant String := "desktop";
   I_Languages     : aliased constant String := "language";
   I_Alias         : aliased constant String := "at";
   I_Identity      : aliased constant String := "key";
   I_Instance      : aliased constant String := "server";
   I_Account_Lists : aliased constant String := "exchange";
   I_Groups        : aliased constant String := "comments outline";
   I_Remote_Users  : aliased constant String := "user times";
   I_Remote_Inst   : aliased constant String := "shield alternate";
   I_Flags         : aliased constant String := "flag";
   I_Users         : aliased constant String := "users";
   I_SMTP          : aliased constant String := "envelope outline";
   I_Following     : aliased constant String := "users";
   I_Followers     : aliased constant String := "user friends";
   I_Feeds         : aliased constant String := "rss";
   I_Stats         : aliased constant String := "chart bar";

   Layout : constant array (Panel) of Panel_Entry :=
     [Instance      => (S_Instance'Access, L_Instance'Access,
                        I_Instance'Access, True),
      Profile       => (S_Profile'Access, L_Profile'Access,
                        I_Profile'Access, False),
      Publishing    => (S_Publishing'Access, L_Publishing'Access,
                        I_Publishing'Access, False),
      Notifications => (S_Notifications'Access, L_Notifications'Access,
                        I_Notifications'Access, False),
      Account       => (S_Account'Access, L_Account'Access,
                        I_Account'Access, False),
      Followers_Policy => (S_Followers_P'Access, L_Followers_P'Access,
                        I_Followers_P'Access, False),
      Location      => (S_Location'Access, L_Location'Access,
                        I_Location'Access, False),
      Retention     => (S_Retention'Access, L_Retention'Access,
                        I_Retention'Access, False),
      Display       => (S_Display'Access, L_Display'Access,
                        I_Display'Access, False),
      Languages     => (S_Languages'Access, L_Languages'Access,
                        I_Languages'Access, False),
      Alias         => (S_Alias'Access, L_Alias'Access,
                        I_Alias'Access, False),
      Identity      => (S_Identity'Access, L_Identity'Access,
                        I_Identity'Access, False),
      Account_Lists => (S_Account_Lists'Access, L_Account_Lists'Access,
                        I_Account_Lists'Access, False),
      Groups        => (S_Groups'Access, L_Groups'Access,
                        I_Groups'Access, False),
      Remote_Users  => (S_Remote_Users'Access, L_Remote_Users'Access,
                        I_Remote_Users'Access, False),
      Remote_Instances => (S_Remote_Inst'Access, L_Remote_Inst'Access,
                        I_Remote_Inst'Access, True),
      Flags         => (S_Flags'Access, L_Flags'Access,
                        I_Flags'Access, True),
      Users         => (S_Users'Access, L_Users'Access,
                        I_Users'Access, True),
      SMTP          => (S_SMTP'Access, L_SMTP'Access,
                        I_SMTP'Access, True),
      Following     => (S_Following'Access, L_Following'Access,
                        I_Following'Access, False),
      Followers     => (S_Followers'Access, L_Followers'Access,
                        I_Followers'Access, False),
      Feeds         => (S_Feeds'Access, L_Feeds'Access,
                        I_Feeds'Access, False),
      Stats         => (S_Stats'Access, L_Stats'Access,
                        I_Stats'Access, True)];

   --  The panel a path names, and whether it named one at all.  The
   --  router asks this rather than matching strings, so a slug that is
   --  not in the table above has no route by construction.
   procedure Resolve
     (Slug  : String;
      Found : out Boolean;
      Which : out Panel);

   --  May this reader open it.  One question, asked by the sidebar and
   --  by the router, so the two cannot disagree.
   function Visible_To (Which : Panel; Is_Admin : Boolean) return Boolean
     is (not Layout (Which).Admin_Only or else Is_Admin);

   --  Which panels the settings form renders itself: the groups the
   --  one big form used to show all at once.  The rest are pages of
   --  their own -- the landing page, the two tables of rules, and the three the
   --  client draws.
   subtype Form_Panel is Panel range Profile .. Identity;

   --  The ones the browser fills in, named by the view it asks for.
   subtype Client_Panel is Panel range Following .. Feeds;

end Stabbypossum_UI_Panels;
