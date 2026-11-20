--  Who a post is delivered to: its followers, the accounts its author
--  follows when it is to the public, the groups it is sent to and the
--  actors it mentions or answers, and nobody else.  A followers-only or
--  a direct post keeps its addressing; a followed group is reached only
--  when the post is sent to it; an instance known only because one of
--  its actors was fetched, whose shared inbox earlier releases collected,
--  gets nothing.

with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Queue;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Recipients_Selftest is
   package Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);
   use type Sets.Set;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   procedure Put (Path, Text : String) is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
      Ada.Text_IO.Put (File, Text);
      Ada.Text_IO.Close (File);
   end Put;

   Root   : constant String := Ada.Command_Line.Argument (1);
   Config : Stabbypossum_Server_Config.Server_Config;
   User   : Stabbypossum_Storage.User;
   Password : Stabbypossum_Storage.Text;

   Public   : constant String := "https://www.w3.org/ns/activitystreams#Public";
   Fan      : constant String := "https://fan.example/users/fan";
   Friend   : constant String := "https://friend.example/users/friend";
   Forum    : constant String := "https://forum.example/c/general";
   Other    : constant String := "https://other.example/c/elsewhere";
   Named    : constant String := "https://named.example/users/named";
   Stranger : constant String := "https://stranger.example/users/stranger";

   function Followers return String is (To_String (User.Actor) & "/followers");

   function Recipients (To, Cc : String) return Sets.Set is
      Message : constant Value :=
        Read ("{""type"":""Create"",""id"":""" & To_String (User.Actor)
              & "/a/1"",""actor"":""" & To_String (User.Actor) & ""","
              & """to"":" & To & ",""cc"":" & Cc & ","
              & """object"":{""type"":""Note"",""id"":"""
              & To_String (User.Actor) & "/p/1""}}");
      List   : constant Value :=
        Stabbypossum_Queue.Delivery_Recipients (Config, User, Message);
      Result : Sets.Set;
   begin
      for Index in 1 .. Length (List) loop
         Result.Include (String'(Get (Get (List, Index))));
      end loop;
      return Result;
   end Recipients;

   function Set_Of (A, B, C, D : String := "") return Sets.Set is
      Result : Sets.Set;
   begin
      if A /= "" then Result.Include (A); end if;
      if B /= "" then Result.Include (B); end if;
      if C /= "" then Result.Include (C); end if;
      if D /= "" then Result.Include (D); end if;
      return Result;
   end Set_Of;

   function Q (S : String) return String is ("""" & S & """");

   procedure Follow (Target : String) is
   begin
      Put (To_String (User.Basedir) & "/following/" & GNAT.MD5.Digest (Target) & ".json",
           "{""type"":""Follow"",""actor"":""" & To_String (User.Actor)
           & """,""object"":""" & Target & """}");
   end Follow;
begin
   Config.Basedir := To_Unbounded_String (Root);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Check (Stabbypossum_Storage.Create_User (Config, "alice", Password)
          and then Stabbypossum_Storage.Open_User (Config, "alice", User),
          "alice created");

   Check (Stabbypossum_Storage.Add_Follower (Config, User, Fan), "a follower");
   Follow (Friend);
   Follow (Forum);
   Follow (Other);
   --  Groups known as groups: followed, and reached only when sent to.
   Check (Stabbypossum_Storage.Overwrite_Object
            (Config, Forum, Read ("{""id"":" & Q (Forum) & ",""type"":""Group""}")),
          "forum stored");
   Check (Stabbypossum_Storage.Overwrite_Object
            (Config, Other, Read ("{""id"":" & Q (Other) & ",""type"":""Group""}")),
          "other group stored");
   --  What 1.4.31 collected: a shared inbox, and the actor it came with.
   Put (Root & "/inbox/" & GNAT.MD5.Digest ("https://stranger.example/inbox"),
        "https://stranger.example/inbox");
   Check (Stabbypossum_Storage.Overwrite_Object
            (Config, Stranger,
             Read ("{""id"":" & Q (Stranger) & ",""type"":""Person"","
                   & """endpoints"":{""sharedInbox"":""https://stranger.example/inbox""}}")),
          "stranger stored");

   Check (Recipients ("[" & Q (Public) & "]", "[" & Q (Followers) & "]")
          = Set_Of (Fan, Friend),
          "public: followers and the accounts followed, not groups nor strangers");
   Check (Recipients ("[" & Q (Followers) & "]", "[" & Q (Public) & "]")
          = Set_Of (Fan, Friend),
          "unlisted: the same");
   Check (Recipients ("[" & Q (Followers) & "]", "[]") = Set_Of (Fan),
          "followers-only: the followers alone");
   Check (Recipients ("[" & Q (Named) & "]", "[]") = Set_Of (Named),
          "direct: whom it names alone");
   Check (Recipients ("[" & Q (Public) & "," & Q (Forum) & "]",
                      "[" & Q (Followers) & "," & Q (Named) & "]")
          = Set_Of (Fan, Friend, Forum, Named),
          "to a group, with a mention: the group and the mentioned too");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("recipients selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Recipients_Selftest;
