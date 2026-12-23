--  A timeline is a Maildir (doc/timeline-maildir.md).  The name of a copy
--  says what it is; a delivery, a replay, an update, a counter and a
--  delete each leave one copy of the entry, in the folder of its state;
--  a window reads names and opens only what it returns; clearing
--  notifications renames them; the purge reads dates from names; and a
--  timeline in the earlier store moves into its Maildir, resuming where
--  an interrupted run stopped.

with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Calendar.Formatting;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Local_Delivery; use Dasyure_Local_Delivery;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_Local_Delivery_Purge;
with Dasyure_Maildir;
with Dasyure_Maildir_Names;
with Dasyure_Server_Config;
with Dasyure_Storage;
with Dasyure_Timeline_Index;

procedure Dasyure_Maildir_Selftest is
   use type Ada.Calendar.Time;
   use type Dasyure_Maildir.Copy_State;
   use type Dasyure_Local_Delivery.Mutation_Operation;
   package Names renames Dasyure_Maildir_Names;

   Failures : Natural := 0;
   Secret   : constant String := "maildir-selftest-secret";

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   --  A key Days_Ago days back, plus Sequence microseconds.
   --  Read once: a key read from the clock at every call changed when a
   --  second ticked between two calls, and a replay was taken for news.
   Now_Seconds : constant Long_Long_Integer :=
     Long_Long_Integer
       (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock));

   function Key_At (Days_Ago : Natural; Sequence : Natural := 0) return String is
      Micros : constant Long_Long_Integer :=
        (Now_Seconds - Long_Long_Integer (Days_Ago) * 86_400) * 1_000_000
        + Long_Long_Integer (Sequence);
   begin
      return Ada.Strings.Fixed.Tail
        (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Micros), Ada.Strings.Both),
         16, '0') & "-000";
   end Key_At;

   function ISO (Days_Ago : Natural) return String is
     (Ada.Calendar.Formatting.Image
        (Ada.Calendar.Clock - Duration (Days_Ago) * 86_400.0) (1 .. 10)
      & "T00:00:00.000Z");

   function Projection_For
     (N : Natural; Created : String := ""; Stars : Natural := 0;
      Text : String := ""; Inner_Boosts : Natural := 0; Inner_Text : String := "";
      Quote_State : String := ""; Reply_Account : String := "";
      Searchable : Boolean := False)
      return Dasyure_JSON.Value
   is
      P : Dasyure_JSON.Value := Create_Object;
   begin
      Set_Field (P, "id", "status-" & Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));
      Set_Field (P, "uri", "object-" & Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));
      if Created /= "" then
         Set_Field (P, "created_at", Created);
      end if;
      if Stars > 0 then
         Set_Field (P, "favourites_count", Integer (Stars));
         Set_Field (P, "favourited", True);
      end if;
      Set_Field (P, "instance_searchable", Searchable);
      if Text /= "" then
         Set_Field (P, "content", Text);
      end if;
      if Inner_Text /= "" then
         declare
            Inner : Dasyure_JSON.Value := Create_Object;
         begin
            Set_Field (Inner, "content", Inner_Text);
            Set_Field (Inner, "instance_searchable", Searchable);
            Set_Field (Inner, "reblogs_count", Integer (Inner_Boosts));
            Set_Field (P, "reblog", Inner);
         end;
      end if;
      if Quote_State /= "" then
         declare
            Quote : Dasyure_JSON.Value := Create_Object;
         begin
            Set_Field (Quote, "state", Quote_State);
            Set_Field (P, "quote", Quote);
         end;
      end if;
      if Reply_Account /= "" then
         Set_Field (P, "in_reply_to_account_id", Reply_Account);
      end if;
      return P;
   end Projection_For;

   function Digest (P : Dasyure_JSON.Value) return String is
     (String'(GNAT.SHA256.Digest (Write (P))));

   function Img (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   function Put
     (Target    : Delivery_Target;
      N         : Natural;
      Arrival   : String;
      Version   : String;
      Operation : Mutation_Operation := Upsert_Operation;
      Created   : String := "";
      Object    : String := "";
      Notification : Boolean := False;
      Counter   : Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind :=
        Dasyure_Local_Delivery_Helpers.No_Counter;
      Stars     : Natural := 0;
      Text      : String := "";
      Inner_Boosts : Natural := 0;
      Inner_Text  : String := "";
      Quote_State : String := "";
      Reply_Account : String := "";
      Searchable : Boolean := False) return Apply_Status
   is
      use type Dasyure_Local_Delivery_Helpers.Counter_Delta_Kind;
      Delta_Or_Delete : constant Boolean :=
        Operation = Delete_Operation
        or else Counter /= Dasyure_Local_Delivery_Helpers.No_Counter;
      P : constant Dasyure_JSON.Value :=
        (if Delta_Or_Delete then Create_Object
         else Projection_For (N, Created, Stars, Text, Inner_Boosts, Inner_Text,
                              Quote_State, Reply_Account, Searchable));
      Mutation : Timeline_Mutation;
      Decode   : Decode_Status;
      Applied  : Apply_Status := Apply_Invalid_Mutation;
   begin
      Create_Mutation
        (Target          => Target,
         Operation       => Operation,
         Entry_Key       => Arrival,
         Mutation_Key    => Version,
         Entry_ID        => "entry-" & Img (N),
         Object_ID       => (if Object = "" then "object-" & Img (N) else Object),
         Revision        => (if Delta_Or_Delete then "" else Digest (P)),
         Projection_Type =>
           (if Notification then Notification_Projection else Status_Projection),
         Projection      => P,
         Result          => Mutation,
         Status          => Decode,
         Counter_Kind    => Counter,
         Counter_Value   =>
           (if Counter = Dasyure_Local_Delivery_Helpers.No_Counter then ""
            else "@someone@remote.example"));
      Check (Decode = Decode_OK, "decode" & Natural'Image (N) & " " & Decode'Image);
      if Decode = Decode_OK then
         Apply (Target, Mutation, Applied);
      end if;
      return Applied;
   end Put;

   function Root_Of (User : Dasyure_Storage.User; Timeline : String) return String is
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (User.Basedir), "maildir-v1"), Timeline));

   --  The copies of one timeline, as the disk lists them.
   function Copies (User : Dasyure_Storage.User; Timeline : String)
     return Dasyure_Maildir.Listing is
     (Dasyure_Maildir.Read (To_String (User.Basedir), Root_Of (User, Timeline)));

   function Count_In
     (List : Dasyure_Maildir.Listing; State : Dasyure_Maildir.Copy_State)
      return Natural
   is
      N : Natural := 0;
   begin
      for C of List.Copies loop
         if C.State = State then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Count_In;

   procedure Write_File (Path, Text : String) is
      F : Ada.Text_IO.File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Ada.Text_IO.Create (F, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (F, Text);
      Ada.Text_IO.Close (F);
   end Write_File;

   Base   : constant String := Ada.Command_Line.Argument (1);
   Config : Dasyure_Server_Config.Server_Config;

   function New_User (UID : String) return Dasyure_Storage.User is
      User : Dasyure_Storage.User;
      Password : Dasyure_Storage.Text;
   begin
      Check (Dasyure_Storage.Create_User (Config, UID, Password), "create " & UID);
      Check (Dasyure_Storage.Open_User (Config, UID, User), "open " & UID);
      return User;
   end New_User;

begin
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");

   --  The name.
   declare
      N : constant Names.Copy_Name :=
        Names.Make (Key_At (1), Names.Posted_Field ("2026-09-12T10:15:00.000Z"),
                    Names.MD5 ("e"), Names.MD5 ("o"),
                    Names.Kind_Field (True, "follow_request"), Key_At (1, 5));
      Back : constant Names.Copy_Name := Names.Parse (Names.Image (N));
   begin
      Check (N.Valid and then Back.Valid and then Names.Image (Back) = Names.Image (N),
             "a name reads back as written");
      Check (To_String (N.Posted) = "20260912T101500Z", "posted field from created_at");
      Check (To_String (N.Kind) = "notification-follow-request", "an underscore in a type");
      Check (Names.Posted_Field ("") = "0" and then Names.Posted_Field ("garbage") = "0",
             "no created_at is posted 0");
      declare
         --  A boost whose Announce had no published is projected at
         --  1970-01-01: the purge must age it from its arrival, a day ago.
         Boost : constant Names.Copy_Name :=
           Names.Make (Key_At (1), Names.Posted_Field ("1970-01-01T00:00:00.000Z"),
                       Names.MD5 ("b"), Names.MD5 ("o"),
                       Names.Kind_Field (False, ""), Key_At (1, 1));
         Known : Boolean;
         Since : constant Ada.Calendar.Time :=
           Names.Reference_Time (Boost, Known);
      begin
         Check (Known and then Since > Ada.Calendar.Clock - 2.0 * 86_400.0,
                "a boost without a post date ages from its arrival");
      end;
      Check (not Names.Parse ("tmp-123.json").Valid
             and then not Names.Parse (Names.Image (N) & ".x").Valid,
             "other names are not copies");
      declare
         --  The search field: one letter after the version, or none.
         Base : constant String := Names.Image (N);
         Stem : constant String := Base (Base'First .. Base'Last - 5);
         I : constant Names.Copy_Name :=
           Names.Make (Key_At (1), "0", Names.MD5 ("e"), Names.MD5 ("o"),
                       "status", Key_At (1, 5), Names.Searchable);
      begin
         Check (Names.Parse (Names.Image (I)).Valid
                and then Names.Parse (Names.Image (I)).Search = Names.Searchable
                and then Names.Image (I) (Names.Image (I)'Last - 6 .. Names.Image (I)'Last)
                  = "_i.json",
                "a searchable copy reads back with its letter");
         Check (Names.Parse (Stem & "_n.json").Search = Names.Unsearchable
                and then Back.Search = Names.No_Search,
                "n reads as not searchable, no field as nothing said");
         Check (not Names.Parse (Stem & "_x.json").Valid
                and then not Names.Parse (Stem & "_in.json").Valid
                and then not Names.Parse (Stem & "_i_n.json").Valid,
                "any other search field is not a copy's");
      end;
   end;

   declare
      Alice : constant Dasyure_Storage.User := New_User ("alice");
      Home  : constant Delivery_Target := User_Target (Alice, Home_Timeline);
      Notes : constant Delivery_Target := User_Target (Alice, Notifications_Timeline);
      Count : Natural;
      Live  : Live_Count_Status;
   begin
      Check (Ready (Home), "a timeline with no earlier store is ready");

      --  Deliver, replay, stale, update.
      Check (Put (Home, 1, Key_At (2, 1), Key_At (2, 1)) = Mutation_Applied, "deliver");
      Check (Put (Home, 1, Key_At (2, 1), Key_At (2, 1)) = Mutation_Replayed, "replay");
      Check (Put (Home, 1, Key_At (2, 1), Key_At (3, 1)) = Mutation_Stale, "older version is stale");
      Check (Put (Home, 1, Key_At (1, 1), Key_At (1, 1)) = Mutation_Applied,
             "a newer version replaces, under another arrival");
      declare
         List : constant Dasyure_Maildir.Listing := Copies (Alice, "home");
      begin
         Check (Natural (List.Copies.Length) = 1
                and then List.Copies (1).State = Dasyure_Maildir.New_State
                and then To_String (List.Copies (1).Bucket) = "0001",
                "one copy of the entry, in new/0001");
         Check (To_String (List.Copies (1).Name.Arrival) = Key_At (2, 1)
                and then To_String (List.Copies (1).Name.Version) = Key_At (1, 1),
                "the second delivery kept the first arrival");
      end;

      --  A counter is a new version of the copy.
      Check (Put (Home, 1, Key_At (2, 1), Key_At (0, 9),
                  Counter => Dasyure_Local_Delivery_Helpers.Add_Star)
             = Mutation_Applied, "a star applies");
      declare
         Items : Dasyure_JSON.Value;
         Next  : Timeline_Cursor;
         More  : Boolean;
         Tag   : Unbounded_String;
         Gen   : Natural;
         Read  : Window_Status;
      begin
         Read_Window (Home, First_Cursor (Home), 20, Items, Next, More, Tag, Gen, Read);
         Check (Read = Window_Read and then Length (Items) = 1
                and then Natural_Field (Get (Items, 1), "favourites_count") = 1,
                "the window shows the star");
         Check (Natural (Copies (Alice, "home").Copies.Length) = 1,
                "the star left one copy");
      end;

      --  Delete, then a late upsert and a late counter.
      Check (Put (Home, 1, Key_At (2, 1), Key_At (0, 10), Delete_Operation) = Mutation_Applied,
             "delete");
      Check (Count_In (Copies (Alice, "home"), Dasyure_Maildir.Gone_State) = 1
             and then Count_In (Copies (Alice, "home"), Dasyure_Maildir.New_State) = 0,
             "the tombstone is in gone/, the copy gone");
      Check (Put (Home, 1, Key_At (2, 1), Key_At (1, 2)) = Mutation_Stale,
             "a late upsert does not bring it back");
      Check (Put (Home, 1, Key_At (2, 1), Key_At (0, 11),
                  Counter => Dasyure_Local_Delivery_Helpers.Add_Star)
             = Mutation_Stale, "a counter on a tombstone is stale");
      Live_Count (Home, Count, Live);
      Check (Live = Live_Count_Read and then Count = 0, "nothing live after the delete");
      Check (Put (Home, 77, Key_At (2, 77), Key_At (0, 13),
                  Counter => Dasyure_Local_Delivery_Helpers.Remove_Reblog)
             = Mutation_Stale,
             "a counter for an entry not here is acknowledged, not retried");

      --  A delivery tried again with the same key, its counts and marks
      --  of another moment, is the same delivery; other words are not.
      declare
         Rita : constant Dasyure_Storage.User := New_User ("rita");
         Feed : constant Delivery_Target := User_Target (Rita, Home_Timeline);
      begin
         Check (Put (Feed, 3, Key_At (2, 3), Key_At (2, 3), Text => "hello")
                = Mutation_Applied, "deliver 3");
         Check (Put (Feed, 3, Key_At (2, 3), Key_At (2, 3), Stars => 4, Text => "hello")
                = Mutation_Replayed, "other counts under the same key are a replay");
         Check (Put (Feed, 3, Key_At (2, 3), Key_At (2, 3), Text => "changed")
                = Mutation_Conflict, "other words under the same key are a conflict");
         Check (Put (Feed, 3, Key_At (2, 3), Key_At (0, 14),
                     Counter => Dasyure_Local_Delivery_Helpers.Add_Star)
                = Mutation_Applied, "a star on it applies");
         Check (Put (Feed, 3, Key_At (2, 3), Key_At (2, 3), Stars => 2, Text => "hello")
                = Mutation_Stale,
                "the delivery tried again after the star is older, not a conflict");

         --  A boost, a quote and a reply, tried again: what other stored
         --  posts said at each try is not what the status says.
         Check (Put (Feed, 4, Key_At (2, 4), Key_At (2, 4), Inner_Text => "inner")
                = Mutation_Applied, "deliver a boost");
         Check (Put (Feed, 4, Key_At (2, 4), Key_At (2, 4), Inner_Text => "inner",
                     Inner_Boosts => 7)
                = Mutation_Replayed, "a boost with other inner counts is a replay");
         Check (Put (Feed, 4, Key_At (2, 4), Key_At (2, 4), Inner_Text => "other")
                = Mutation_Conflict, "a boost of other words is a conflict");
         Check (Put (Feed, 5, Key_At (2, 5), Key_At (2, 5), Quote_State => "deleted")
                = Mutation_Applied, "deliver a quote");
         Check (Put (Feed, 5, Key_At (2, 5), Key_At (2, 5), Quote_State => "accepted")
                = Mutation_Replayed, "a quote whose quoted post came is a replay");
         Check (Put (Feed, 6, Key_At (2, 6), Key_At (2, 6), Text => "re")
                = Mutation_Applied, "deliver a reply");
         Check (Put (Feed, 6, Key_At (2, 6), Key_At (2, 6), Text => "re",
                     Reply_Account => "parent-author")
                = Mutation_Replayed, "a reply whose parent came is a replay");

         --  Whether a search may find it follows the author's profile,
         --  which may have been fetched between the two tries.
         Check (Put (Feed, 7, Key_At (2, 7), Key_At (2, 7), Text => "found")
                = Mutation_Applied, "deliver before the author's profile came");
         Check (Put (Feed, 7, Key_At (2, 7), Key_At (2, 7), Text => "found",
                     Searchable => True)
                = Mutation_Replayed, "an author now indexable is a replay");
         Check (Put (Feed, 8, Key_At (2, 8), Key_At (2, 8), Inner_Text => "inner")
                = Mutation_Applied, "deliver a boost before the profile came");
         Check (Put (Feed, 8, Key_At (2, 8), Key_At (2, 8), Inner_Text => "inner",
                     Searchable => True)
                = Mutation_Replayed, "a boost of an author now indexable is a replay");
      end;

      --  A conflict: the same entry bound to another object.
      Check (Put (Home, 2, Key_At (2, 2), Key_At (2, 2)) = Mutation_Applied, "deliver 2");
      Check (Put (Home, 2, Key_At (2, 2), Key_At (1, 3), Object => "other") = Mutation_Conflict,
             "another object under the same entry is a conflict");

      --  A crash between the rename of a new version and the removal of
      --  the old one: the read shows the newer, the next delivery tidies.
      declare
         List : constant Dasyure_Maildir.Listing := Copies (Alice, "home");
         Old  : Dasyure_Maildir.Copy;
      begin
         for C of List.Copies loop
            if C.State = Dasyure_Maildir.New_State then
               Old := C;
            end if;
         end loop;
         declare
            Stale_Name : constant Names.Copy_Name :=
              Names.Make (To_String (Old.Name.Arrival), "0",
                          To_String (Old.Name.Entry_MD5), To_String (Old.Name.Object_MD5),
                          "status", Key_At (5, 5));
            Found : Boolean;
            Text : constant String :=
              Dasyure_Maildir.Content (To_String (Alice.Basedir), Root_Of (Alice, "home"),
                                            Old, Found);
            Marked : Boolean := False;
         begin
            --  A crash leaves the index dirty when a file is placed before
            --  its index line; the next use rebuilds from the listing.
            --  Drop the live cache first, as a restart would.
            Dasyure_Timeline_Index.Set_Memory_Cap (1);
            Dasyure_Timeline_Index.Set_Memory_Cap
              (Dasyure_Timeline_Index.Default_Memory_Cap);
            Dasyure_Timeline_Index.Begin_Mutation
              (To_String (Alice.Basedir), Root_Of (Alice, "home"), Marked);
            Check (Marked, "the stale copy's timeline is marked dirty");
            Check (Found and then Dasyure_Maildir.Place
                     (To_String (Alice.Basedir), Root_Of (Alice, "home"),
                      Dasyure_Maildir.New_State, "0001", Stale_Name, Text),
                   "an older copy left by a crash");
         end;
         Live_Count (Home, Count, Live);
         Check (Count = 1, "two versions of one entry count once");
         Check (Put (Home, 2, Key_At (2, 2), Key_At (0, 12)) = Mutation_Applied, "update 2");
         Check (Count_In (Copies (Alice, "home"), Dasyure_Maildir.New_State) = 1,
                "the update removed every older copy");
      end;

      --  A window: newest first, a cursor, an end, an ETag.
      for N in 10 .. 34 loop
         Check (Put (Home, N, Key_At (1, N), Key_At (1, N)) = Mutation_Applied,
                "deliver" & Natural'Image (N));
      end loop;
      declare
         Items, Second : Dasyure_JSON.Value;
         Next, After : Timeline_Cursor;
         More, More2 : Boolean;
         Tag, Tag2 : Unbounded_String;
         Gen : Natural;
         Read : Window_Status;
         Wire : Unbounded_String;
         Coded : Cursor_Status;
         Back : Timeline_Cursor;
      begin
         Read_Window (Home, First_Cursor (Home), 20, Items, Next, More, Tag, Gen, Read);
         Check (Read = Window_Read and then Length (Items) = 20 and then More,
                "twenty, and more");
         Check (String_Field (Get (Items, 1), "id") = "status-34"
                and then String_Field (Get (Items, 20), "id") = "status-15",
                "newest arrival first");
         Encode_Cursor (Home, Secret, Next, Wire, Coded);
         Check (Coded = Cursor_Ready, "cursor encodes");
         Decode_Cursor (Home, Secret, To_String (Wire), Back, Coded);
         Check (Coded = Cursor_Ready, "cursor decodes");
         Read_Window (Home, Back, 20, Second, After, More2, Tag2, Gen, Read);
         Check (Read = Window_Read and then Length (Second) = 6 and then not More2,
                "the rest, and the end: six with entry 2");
         Check (Tag /= Tag2 and then Length (Tag) = 66, "another window, another ETag");
      end;

      --  Windows that share the names read them once, and show the
      --  timeline as it was at the first.
      declare
         Names : Timeline_Names;
         Items : Dasyure_JSON.Value;
         Here, Next : Timeline_Cursor := First_Cursor (Home);
         More : Boolean := True;
         Tag : Unbounded_String;
         Gen, Seen : Natural := 0;
         Read : Window_Status;
         Before : constant Natural := Listings_Read;
      begin
         while More loop
            Read_Window (Home, Names, Here, 7, Items, Next, More, Tag, Gen, Read);
            Check (Read = Window_Read and then Gen = 26, "a window of shared names");
            for Index in 1 .. Length (Items) loop
               Check (Seen >= 25
                      or else String_Field (Get (Items, Index), "id")
                        = "status-" & Ada.Strings.Fixed.Trim
                            (Natural'Image (34 - Seen), Ada.Strings.Both),
                      "shared names, entry" & Natural'Image (Seen + 1));
               Seen := Seen + 1;
            end loop;
            Here := Next;
         end loop;
         Check (Seen = 26, "every entry once");
         Check (Listings_Read = Before + 1, "four windows, one listing");
         Read_Window (Notes, Names, First_Cursor (Notes), 7, Items, Next, More, Tag, Gen, Read);
         Check (Read = Window_Empty and then Gen = 0,
                "the names of one timeline are not another's");
      end;

      --  Notifications: clearing renames new/ into cur/.
      for N in 50 .. 52 loop
         Check (Put (Notes, N, Key_At (1, N), Key_At (1, N), Notification => True)
                = Mutation_Applied, "notification" & Natural'Image (N));
      end loop;
      declare
         Cleared : Notification_Clear_Status;
         Items : Dasyure_JSON.Value;
         Next : Timeline_Cursor;
         More : Boolean;
         Tag : Unbounded_String;
         Gen : Natural;
         Read : Window_Status;
         Identity : Unbounded_String;
      begin
         Clear_Notifications (Notes, Cleared);
         Check (Cleared = Notifications_Cleared, "clear");
         Check (Count_In (Copies (Alice, "notifications"), Dasyure_Maildir.Cur_State) = 3,
                "three in cur/");
         Clear_Notifications (Notes, Cleared);
         Check (Cleared = Notifications_Already_Clear, "clear again");
         Read_Window (Notes, First_Cursor (Notes), 20, Items, Next, More, Tag, Gen, Read);
         Check (Read = Window_Empty, "cleared notifications are not shown");
         Find_Notification (Notes, "status-51", Identity, Read);
         Check (Read = Window_Read and then To_String (Identity) = "entry-51",
                "a cleared notification can still be dismissed");
      end;
   end;

   --  The purge reads dates from names.
   declare
      Bob  : constant Dasyure_Storage.User := New_User ("bob");
      Home : constant Delivery_Target := User_Target (Bob, Home_Timeline);
      Expired : Unbounded_String;
      Complete : Boolean;
      procedure Note (Entry_ID, Object_ID : String) is
         pragma Unreferenced (Entry_ID);
      begin
         Append (Expired, Object_ID & ";");
      end Note;
   begin
      Check (Put (Home, 1, Key_At (50), Key_At (50), Created => ISO (50)) = Mutation_Applied, "old");
      Check (Put (Home, 2, Key_At (3), Key_At (3), Created => ISO (60)) = Mutation_Applied,
             "old post, arrived late");
      Check (Put (Home, 3, Key_At (3, 1), Key_At (3, 1), Created => ISO (3)) = Mutation_Applied,
             "new");
      Check (Put (Home, 4, Key_At (20), Key_At (20)) = Mutation_Applied, "to delete");
      Check (Put (Home, 4, Key_At (20), Key_At (10), Delete_Operation) = Mutation_Applied,
             "deleted ten days ago");
      Scan_Expired (Home, Ada.Calendar.Clock - 45.0 * 86_400.0, Note'Access, Complete);
      Check (Complete
             and then (To_String (Expired) = "object-2;object-1;"
                       or else To_String (Expired) = "object-1;object-2;"),
             "the old entry and the old post are expired: " & To_String (Expired));
      Check (Count_In (Copies (Bob, "home"), Dasyure_Maildir.Gone_State) = 0,
             "a tombstone older than a week is removed");
   end;

   --  The purge of notifications: an older notification names the post as
   --  its object and the activity as its entry, and two can be about the
   --  same post.  Each goes by its own entry (it went by the post: one at
   --  most, and that one was a conflict).
   declare
      Dora  : constant Dasyure_Storage.User := New_User ("dora");
      Notes : constant Delivery_Target := User_Target (Dora, Notifications_Timeline);
      Found : Unbounded_String;
      Complete : Boolean;
      Entries : array (1 .. 2) of Unbounded_String;
      Count : Natural := 0;
      procedure Note (Entry_ID, Object_ID : String) is
      begin
         Append (Found, Entry_ID & "|" & Object_ID & ";");
         if Count < Entries'Last then
            Count := Count + 1;
            Entries (Count) := To_Unbounded_String (Entry_ID);
         end if;
      end Note;
   begin
      Check (Put (Notes, 71, Key_At (50), Key_At (50), Created => ISO (50),
                  Object => "status-shared", Notification => True) = Mutation_Applied,
             "old notification");
      Check (Put (Notes, 72, Key_At (49), Key_At (49), Created => ISO (49),
                  Object => "status-shared", Notification => True) = Mutation_Applied,
             "second old notification about the same post");
      Scan_Expired (Notes, Ada.Calendar.Clock - 45.0 * 86_400.0, Note'Access, Complete);
      Check (Complete and then Count = 2,
             "both notifications are expired: " & To_String (Found));
      for E of Entries (1 .. Count) loop
         declare
            Entry_Key, Mutation_Key : Unbounded_String;
            Prepared : Dasyure_Local_Delivery_Purge.Delete_Preparation_Status;
            use type Dasyure_Local_Delivery_Purge.Delete_Preparation_Status;
            N : constant Natural :=
              Natural'Value (To_String (E) (To_String (E)'First + 6 .. To_String (E)'Last));
         begin
            Dasyure_Local_Delivery_Purge.Prepare_Delete
              (Notes, "status-shared", Entry_Key, Mutation_Key, Prepared,
               Entry_ID => To_String (E));
            Check (Prepared = Dasyure_Local_Delivery_Purge.Delete_Ready,
                   "delete prepared for " & To_String (E) & ": " & Prepared'Image);
            Check (Put (Notes, N, To_String (Entry_Key), To_String (Mutation_Key),
                        Delete_Operation, Object => "status-shared",
                        Notification => True) = Mutation_Applied,
                   "notification deleted by its entry: " & To_String (E));
         end;
      end loop;
      Check (Count_In (Copies (Dora, "notifications"), Dasyure_Maildir.Gone_State) = 2,
             "both notifications are gone");
   end;

   --  The migration from the earlier store.
   declare
      Carol : constant Dasyure_Storage.User := New_User ("carol");
      Home  : constant Delivery_Target := User_Target (Carol, Home_Timeline);
      Notes : constant Delivery_Target := User_Target (Carol, Notifications_Timeline);
      Dir   : constant String := To_String (Carol.Basedir);

      function Mutation_JSON
        (N : Natural; Operation : String; Timeline : String;
         With_Counter : Boolean := False) return Dasyure_JSON.Value
      is
         M : Dasyure_JSON.Value := Create_Object;
         P : constant Dasyure_JSON.Value :=
           (if Operation = "delete" or else With_Counter then Create_Object
            else Projection_For (N));
      begin
         Set_Field (M, "operation", Operation);
         Set_Field (M, "timeline", Timeline);
         Set_Field (M, "entry_key", Key_At (1, N));
         Set_Field (M, "mutation_key", Key_At (1, N));
         Set_Field (M, "entry_id", "entry-" & Img (N));
         Set_Field (M, "object_id", "object-" & Img (N));
         Set_Field (M, "revision",
                    (if Operation = "delete" or else With_Counter then "" else Digest (P)));
         Set_Field (M, "projection_kind",
                    (if Timeline = "notifications" then "notification" else "status"));
         Set_Field (M, "projection", P);
         if With_Counter then
            declare
               C : Dasyure_JSON.Value := Create_Object;
            begin
               Set_Field (C, "kind", "add_star");
               Set_Field (C, "value", "@x@y");
               Set_Field (M, "counter", C);
            end;
         end if;
         return M;
      end Mutation_JSON;

      procedure Legacy_Record (Timeline : String; M : Dasyure_JSON.Value) is
         R : Dasyure_JSON.Value := Create_Object;
      begin
         Set_Field (R, "mutation", M);
         Write_File
           (Dir & "/local-delivery-state-v1/" & Timeline & "/entries/entry-"
            & String'(GNAT.SHA256.Digest (String_Field (M, "entry_id"))) & ".json",
            Write (R));
      end Legacy_Record;

      function Page_Item (M : Dasyure_JSON.Value; Stars : Natural) return Dasyure_JSON.Value is
         I : Dasyure_JSON.Value := Create_Object;
         P : Dasyure_JSON.Value := Dasyure_JSON.Field (M, "projection");
      begin
         Set_Field (P, "favourites_count", Integer (Stars));
         Set_Field (I, "entry_key", String_Field (M, "entry_key"));
         Set_Field (I, "mutation_key", String_Field (M, "mutation_key"));
         Set_Field (I, "entry_id", String_Field (M, "entry_id"));
         Set_Field (I, "object_id", String_Field (M, "object_id"));
         Set_Field (I, "revision", String_Field (M, "revision"));
         Set_Field (I, "projection_kind", String_Field (M, "projection_kind"));
         Set_Field (I, "deleted", False);
         Set_Field (I, "projection", P);
         Set_Field (I, "source_revision", String_Field (M, "revision"));
         return I;
      end Page_Item;

      Items : Dasyure_JSON.Value := Create_Array;
      Copied : Natural;
      Complete : Boolean;
   begin
      --  Home: 1 and 2 live in the pages, 3 live but out of the pages,
      --  4 a tombstone, 5 a counter whose post left the pages.
      for N in 1 .. 3 loop
         Legacy_Record ("home", Mutation_JSON (N, "upsert", "home"));
      end loop;
      Legacy_Record ("home", Mutation_JSON (4, "delete", "home"));
      Legacy_Record ("home", Mutation_JSON (5, "upsert", "home", With_Counter => True));
      Append (Items, Page_Item (Mutation_JSON (1, "upsert", "home"), 2));
      declare
         Head : Dasyure_JSON.Value := Create_Object;
         Page : Dasyure_JSON.Value := Create_Object;
         Rest : Dasyure_JSON.Value := Create_Array;
      begin
         Set_Field (Head, "items", Items);
         Write_File (Dir & "/timeline-v1/home/head.json", Write (Head));
         Append (Rest, Page_Item (Mutation_JSON (2, "upsert", "home"), 0));
         Set_Field (Page, "items", Rest);
         Write_File (Dir & "/timeline-v1/home/pages/page-x.json", Write (Page));
      end;
      --  Notifications: 7 cleared by the watermark, 8 after it.
      Legacy_Record ("notifications", Mutation_JSON (7, "upsert", "notifications"));
      Legacy_Record ("notifications", Mutation_JSON (8, "upsert", "notifications"));
      Write_File (Dir & "/timeline-v1/notifications/watermark.json",
                  "{""schema"":1,""cleared_through"":""" & Key_At (1, 7) & """}");

      Check (not Ready (Home), "a timeline in the earlier store waits for its migration");
      Check (Put (Home, 9, Key_At (1, 9), Key_At (1, 9)) = Journal_Not_Recovered,
             "and takes no job meanwhile");

      --  An interrupted run: the marker is there, one copy written.
      Ada.Directories.Create_Path (Dir & "/maildir-v1/home.migrating");
      Migrate (Home, Copied, Complete);
      Check (Complete and then Copied = 4, "home migrates: three live and a tombstone"
             & Natural'Image (Copied));
      Ada.Directories.Create_Path (Dir & "/maildir-v1/home.migrating");
      Migrate (Home, Copied, Complete);
      Check (Complete and then Copied = 0, "a resumed migration writes nothing twice");
      Check (Ready (Home), "ready once migrated");
      declare
         List : constant Dasyure_Maildir.Listing := Copies (Carol, "home");
         Items : Dasyure_JSON.Value;
         Next : Timeline_Cursor;
         More : Boolean;
         Tag : Unbounded_String;
         Gen : Natural;
         Read : Window_Status;
      begin
         Check (Count_In (List, Dasyure_Maildir.New_State) = 3
                and then Count_In (List, Dasyure_Maildir.Gone_State) = 1,
                "three in new/, one in gone/");
         Read_Window (Home, First_Cursor (Home), 20, Items, Next, More, Tag, Gen, Read);
         Check (Read = Window_Read and then Length (Items) = 3
                and then String_Field (Get (Items, 1), "id") = "status-3",
                "the migrated window, newest first");
         Check (Natural_Field (Get (Items, 3), "favourites_count") = 2,
                "the counters come from the pages");
      end;
      Migrate (Notes, Copied, Complete);
      Check (Complete and then Copied = 2, "notifications migrate");
      Check (Count_In (Copies (Carol, "notifications"), Dasyure_Maildir.Cur_State) = 1
             and then Count_In (Copies (Carol, "notifications"), Dasyure_Maildir.New_State) = 1,
             "the cleared one in cur/, the other in new/");
      Check (not Ada.Directories.Exists (Dir & "/local-delivery-state-v1/home")
             and then not Ada.Directories.Exists (Dir & "/timeline-v1/home")
             and then Ada.Directories.Exists (Dir & "/user.json"),
             "the earlier store of a ready timeline is removed, nothing else");
      Check (not Ada.Directories.Exists (Dir & "/timeline-v1")
             and then not Ada.Directories.Exists (Dir & "/local-delivery-state-v1"),
             "and its parent folders once empty");
      --  A timeline whose earlier store holds nothing is ready after its
      --  migration all the same.
      declare
         Authored : constant Delivery_Target := User_Target (Carol, Authored_Timeline);
      begin
         Ada.Directories.Create_Path (Dir & "/local-delivery-state-v1/authored");
         Check (not Ready (Authored), "an empty earlier store waits too");
         Migrate (Authored, Copied, Complete);
         Check (Complete and then Copied = 0 and then Ready (Authored),
                "and is ready once migrated, with nothing to copy");
      end;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("maildir selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Maildir_Selftest;
