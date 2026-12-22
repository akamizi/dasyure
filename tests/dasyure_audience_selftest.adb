--  The servers audience sends a public post to (doc/audience.md): met
--  servers are chosen met longest ago first, never this one, one the
--  social network reaches or one with a None row; a server that took a
--  copy becomes active and is chosen first, one that refused goes to
--  failed and is chosen last.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Dasyure_Audience;
with Dasyure_JSON;
with Dasyure_Policy_Levels;
with Dasyure_Remote_Policy_Rows;
with Dasyure_Server_Config;
with Dasyure_Spool_Helpers;

procedure Dasyure_Audience_Selftest is
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Root   : constant String := Ada.Command_Line.Argument (1);
   Config : Dasyure_Server_Config.Server_Config;

   function Inbox (Host : String) return String is
     ("https://" & Host & "/inbox");

   function Actor (Host : String) return String is
     ("https://" & Host & "/users/someone");

   function Chosen (Reached : Dasyure_JSON.Value) return String is
      Result : Unbounded_String;
      Items  : constant Dasyure_JSON.Value :=
        Dasyure_Audience.Recipients (Config, Reached);
   begin
      for I in 1 .. Dasyure_JSON.Length (Items) loop
         Append (Result, String'(Dasyure_JSON.Get
                   (Dasyure_JSON.Element (Items, I))) & " ");
      end loop;
      return To_String (Result);
   end Chosen;

   None_Reached : constant Dasyure_JSON.Value :=
     Dasyure_JSON.Create_Array;

   function In_Dir (Dir, Host : String) return Boolean is
     (Ada.Directories.Exists (Root & "/audience/" & Dir & "/" & Host));
begin
   Config.Basedir := To_Unbounded_String (Root);
   Config.Baseurl := To_Unbounded_String ("https://local.example");

   --  Met one second apart, so their order is the files' order.
   Dasyure_Audience.Meet (Config, Actor ("a.example"), Actor ("a.example"), Inbox ("a.example"));
   delay 1.1;
   Dasyure_Audience.Meet (Config, Actor ("b.example"), Actor ("b.example"), Inbox ("b.example"));
   delay 1.1;
   Dasyure_Audience.Meet (Config, Actor ("c.example"), Actor ("c.example"), Inbox ("c.example"));
   Dasyure_Audience.Meet (Config, Actor ("local.example"), Actor ("local.example"), Inbox ("local.example"));
   --  A document fetched from one host that claims an id and an inbox on
   --  another does not meet that one.
   Dasyure_Audience.Meet
     (Config, Actor ("evil.example"), Actor ("victim.example"), Inbox ("victim.example"));
   --  An actor naming another server's inbox does not meet that server.
   Dasyure_Audience.Meet (Config, Actor ("evil.example"), Actor ("evil.example"), Inbox ("victim.example"));
   Dasyure_Audience.Meet (Config, Actor ("a.example"), Actor ("a.example"), Inbox ("a.example"));
   Dasyure_Audience.Meet (Config, "not a url", "not a url", "not a url");
   Check (In_Dir ("new", "a.example") and then In_Dir ("new", "c.example"),
          "met servers are in new/");
   Check (not In_Dir ("new", "local.example"), "this server is never met");
   Check (not In_Dir ("new", "victim.example"),
          "a shared inbox on another host than the actor's is not met");
   Check (Chosen (None_Reached) =
            Inbox ("a.example") & " " & Inbox ("b.example") & " "
            & Inbox ("c.example") & " ",
          "met longest ago first: " & Chosen (None_Reached));

   declare
      Reached : Dasyure_JSON.Value := Dasyure_JSON.Create_Array;
   begin
      Dasyure_JSON.Append
        (Reached, Dasyure_JSON.Create ("b.example"));
      Check (Chosen (Reached) =
               Inbox ("a.example") & " " & Inbox ("c.example") & " ",
             "a server the social network reaches is skipped: "
             & Chosen (Reached));
   end;

   --  Each door gets the servers of its lanes, and the four together get
   --  them all.
   declare
      All_Doors : Natural := 0;
   begin
      for Door in 0 .. 3 loop
         declare
            Items : constant Dasyure_JSON.Value :=
              Dasyure_Audience.Recipients (Config, None_Reached, Door);
         begin
            for I in 1 .. Dasyure_JSON.Length (Items) loop
               declare
                  Inbox : constant String := Dasyure_JSON.Get
                    (Dasyure_JSON.Element (Items, I));
                  Host : constant String :=
                    Inbox (Inbox'First + 8 .. Inbox'Last - 6);
               begin
                  Check (Integer (Dasyure_Spool_Helpers.V2_Lane_Of_Host
                                    (Host)) / 2 = Door,
                         Host & " is behind door" & Integer'Image (Door));
               end;
            end loop;
            All_Doors := All_Doors + Dasyure_JSON.Length (Items);
         end;
      end loop;
      Check (All_Doors = 3, "the four doors share the servers:"
             & Natural'Image (All_Doors));
   end;

   --  c took a copy: active, chosen first.  a refused: failed, last.
   Dasyure_Audience.Note_Answer (Config, Inbox ("c.example"), True);
   Dasyure_Audience.Note_Answer (Config, Inbox ("a.example"), False);
   Check (In_Dir ("active", "c.example") and then not In_Dir ("new", "c.example"),
          "an accepted copy makes the server active");
   Check (In_Dir ("failed", "a.example") and then not In_Dir ("new", "a.example"),
          "a refused copy moves the server to failed");
   Check (Chosen (None_Reached) =
            Inbox ("c.example") & " " & Inbox ("b.example") & " "
            & Inbox ("a.example") & " ",
          "active, then new, then failed: " & Chosen (None_Reached));

   --  An active server that refuses goes to failed too.
   Dasyure_Audience.Note_Answer (Config, Inbox ("c.example"), False);
   Check (In_Dir ("failed", "c.example") and then not In_Dir ("active", "c.example"),
          "an active server that refuses leaves active");

   --  A None row bars a server; its file stays.
   declare
      Item : Dasyure_Remote_Policy_Rows.Row;
   begin
      Item.Target := To_Unbounded_String ("b.example");
      Item.Level := Dasyure_Policy_Levels.None;
      Item.Origin := To_Unbounded_String ("hand");
      Check (Dasyure_Remote_Policy_Rows.Save
               (Root, Dasyure_Remote_Policy_Rows.Instance_Table (Root), Item),
             "a None row is written");
   end;
   Check (Chosen (None_Reached) =
            Inbox ("a.example") & " " & Inbox ("c.example") & " ",
          "a server with a None row is not chosen: " & Chosen (None_Reached));
   Check (In_Dir ("new", "b.example"), "a barred server's file stays");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("audience self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("audience self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Audience_Selftest;
