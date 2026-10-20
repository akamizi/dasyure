--  Starting on data the previous release left: the upgrade path, run as
--  two processes because a partition's recovery belongs to the process
--  that ran it.
--
--    before BASE  -- the old install: a user, a queued job turned into a
--                    blog_transform, the user's blog folders and a blog
--                    partition of the spool;
--    after BASE   -- the next start: the blog is retired, the spool is
--                    prepared, and nothing of the blog is left -- the
--                    queued blog_transform no longer decodes, and the tmp
--                    thread, which owns it, routes it to terminal.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with Stabbypossum_Blog_Retirement;
with Stabbypossum_FS;
with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sanitizer_Session;
with Stabbypossum_Server_Config;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_V2_Activation;
with Stabbypossum_Spool_V2_Runtime;

procedure Stabbypossum_Spool_V2_Activation_Selftest is
   use type Stabbypossum_Spool_V2_Activation.Activation_Status;

   Phase : constant String :=
     (if Ada.Command_Line.Argument_Count = 2
      then Ada.Command_Line.Argument (1) else "");
   Base : constant String :=
     (if Ada.Command_Line.Argument_Count = 2
      then Ada.Command_Line.Argument (2) else "");
   UID : constant String := "alice";
   Failures : Natural := 0;
   Config : Stabbypossum_Server_Config.Server_Config;

   procedure Check (OK : Boolean; Name : String) is
   begin
      if not OK then
         Ada.Text_IO.Put_Line ("FAIL " & Name);
         Failures := Failures + 1;
      end if;
   end Check;

   function Spool return String is (Ada.Directories.Compose (Base, "spool"));
   function User_Dir return String is
     (Ada.Directories.Compose (Ada.Directories.Compose (Base, "user"), UID));

   function Partition (Timeline : Stabbypossum_Spool_Helpers.V2_Local_Timeline)
     return String is
     (Ada.Directories.Compose
        (Spool, Stabbypossum_Spool_Helpers.V2_Local_Partition (UID, Timeline)));

   --  The blog partition's name: the groups partition's, with the letter
   --  the blog had.
   function Blog_Partition return String is
      Groups : constant String := Partition (Stabbypossum_Spool_Helpers.V2_Local_Groups);
   begin
      return Groups (Groups'First .. Groups'Last - 1) & "b";
   end Blog_Partition;

   --  Files under Root, in a folder named Folder somewhere on the path,
   --  whose text contains Text.
   function Files_With (Root, Folder, Text : String) return Natural is
      Found : Natural := 0;

      procedure Walk (Dir : String; Inside : Boolean) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Dir, "");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory and then Name /= "." and then Name /= ".."
               then
                  Walk (Full_Name (Item), Inside or else Name = Folder);
               elsif Kind (Item) = Ordinary_File and then Inside then
                  declare
                     File : Ada.Text_IO.File_Type;
                     All_Text : Unbounded_String;
                  begin
                     Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Full_Name (Item));
                     while not Ada.Text_IO.End_Of_File (File) loop
                        Append (All_Text, Ada.Text_IO.Get_Line (File));
                     end loop;
                     Ada.Text_IO.Close (File);
                     if Index (All_Text, Text) /= 0 then
                        Found := Found + 1;
                     end if;
                  end;
               end if;
            end;
         end loop;
         End_Search (Search);
      end Walk;
   begin
      if Ada.Directories.Exists (Root) then
         Walk (Root, False);
      end if;
      return Found;
   end Files_With;

   --  The queued job's control, rewritten as the kind the old release had.
   procedure Make_Blog_Transform is
      procedure Walk (Dir : String) is
         use Ada.Directories;
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         Start_Search (Search, Dir, "");
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory and then Name /= "." and then Name /= ".."
               then
                  Walk (Full_Name (Item));
               elsif Kind (Item) = Ordinary_File
                 and then Ada.Strings.Fixed.Tail (Name, 5) = ".json"
               then
                  declare
                     Path : constant String := Full_Name (Item);
                     Text : constant String :=
                       Stabbypossum_FS.Read_Text_File_Under (Base, Path);
                     Mark : constant String := """kind"":""scheduled""";
                     At_Mark : constant Natural := Ada.Strings.Fixed.Index (Text, Mark);
                  begin
                     if At_Mark /= 0 then
                        Check
                          (Stabbypossum_FS.Write_Text_File_Under
                             (Base, Path,
                              Text (Text'First .. At_Mark - 1)
                              & """kind"":""blog_transform"""
                              & Text (At_Mark + Mark'Length .. Text'Last)),
                           "the old kind is written");
                     end if;
                  end;
               end if;
            end;
         end loop;
         End_Search (Search);
      end Walk;
   begin
      Walk (Spool);
   end Make_Blog_Transform;

   Activation : Stabbypossum_Spool_V2_Activation.Activation_Status;
   Session : Stabbypossum_Sanitizer_Session.Session;
   Cycle : Stabbypossum_Sanitizer_Session.Cycle_Status;
   Now_Us : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
     Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds;
begin
   if Phase not in "before" | "after" or else Base = "" then
      Ada.Text_IO.Put_Line ("usage: activation_selftest before|after <dir>");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");

   if Phase = "before" then
      Ada.Directories.Create_Path (User_Dir);
      Check (Stabbypossum_FS.Write_Text_File_Under
               (Base, Ada.Directories.Compose (User_Dir, "user.json"),
                "{""public_key"":""pem""}"),
             "a user");
      Stabbypossum_Spool_V2_Activation.Prepare (Config, Activation);
      Check (Activation = Stabbypossum_Spool_V2_Activation.Activation_Ready,
             "the old install's spool is ready");
      Check (Stabbypossum_Queue_Publisher.Publish_Scheduled
               (Base, UID, "https://local.example/alice/p/1",
                "2026-09-07T12:00:00Z"),
             "a job is queued");
      Make_Blog_Transform;
      Check (Files_With (Spool, "tmp", "blog_transform") = 1,
             "a blog_transform waits in tmp");

      Ada.Directories.Create_Path (Ada.Directories.Compose (User_Dir, "blog"));
      Check (Stabbypossum_FS.Write_Text_File_Under
               (Base, Ada.Directories.Compose
                  (Ada.Directories.Compose (User_Dir, "blog"), "article.json"),
                "{}"),
             "a blog article");
      Ada.Directories.Create_Path
        (Ada.Directories.Compose
           (Ada.Directories.Compose (User_Dir, "timeline-v1"), "blog"));
      Ada.Directories.Create_Path
        (Ada.Directories.Compose (Blog_Partition, "ready"));
   else
      Stabbypossum_Blog_Retirement.Run (Config);
      Stabbypossum_Spool_V2_Activation.Prepare (Config, Activation);
      Check (Activation = Stabbypossum_Spool_V2_Activation.Activation_Ready,
             "the upgraded spool is ready");
      Check (not Ada.Directories.Exists (Ada.Directories.Compose (User_Dir, "blog")),
             "the blog articles are gone");
      Check (not Ada.Directories.Exists
               (Ada.Directories.Compose
                  (Ada.Directories.Compose (User_Dir, "timeline-v1"), "blog")),
             "the blog timeline is gone");
      Check (not Ada.Directories.Exists (Blog_Partition),
             "the blog partition is gone");
      Check (Ada.Directories.Exists
               (Partition (Stabbypossum_Spool_Helpers.V2_Local_Groups)),
             "the groups partition exists");
      --  The tmp folder's thread, as it runs in the server.
      Stabbypossum_Sanitizer_Session.Open
        (Session, Base, Stabbypossum_Spool_V2_Runtime.Generation);
      for Pass in 1 .. 3 loop
         Stabbypossum_Sanitizer_Session.Route_One (Session, Config, Now_Us, Cycle);
      end loop;
      Check (Files_With (Spool, "tmp", "blog_transform") = 0,
             "no blog_transform is left to work");
      Check (Files_With (Spool, "terminal", "blog_transform") = 1,
             "the blog_transform is in terminal");
   end if;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("activation " & Phase & " self-test ok");
   else
      Ada.Text_IO.Put_Line
        ("activation " & Phase & " self-test failed:" & Natural'Image (Failures));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_V2_Activation_Selftest;
