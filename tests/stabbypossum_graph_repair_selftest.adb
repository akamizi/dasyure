--  The graph repair counts only what an actor signed and addressed to its
--  own followers, never someone the user unfollowed, and a stranger is
--  due a Follow at three activities on two days.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.MD5;

with Stabbypossum_FS;
with Stabbypossum_Graph_Repair;
with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Server_Config;
with Stabbypossum_Storage;

procedure Stabbypossum_Graph_Repair_Selftest is
   LF : constant Character := ASCII.LF;
   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Config : Stabbypossum_Server_Config.Server_Config;
   User   : Stabbypossum_Storage.User;
   Lost   : constant String := "https://peer.example/users/lost";
   Left   : constant String := "https://peer.example/users/left";

   function Post (Actor, Address : String) return Value is
     (Read
        ("{""type"":""Create"",""actor"":""" & Actor & ""","
         & """to"":[""" & Address & """],""cc"":[],"
         & """object"":{""type"":""Note"",""attributedTo"":""" & Actor
         & """}}"));

   function Record_Of (Actor : String) return String is
     (Ada.Directories.Compose
        (To_String (User.Basedir) & "/graph-repair/stranger",
         GNAT.MD5.Digest (Actor)));

   function Days_Of (Actor : String) return Natural is
      Text  : constant String :=
        (if Stabbypossum_FS.Exists (Record_Of (Actor))
         then Stabbypossum_FS.Read_Text_File_Under
                (To_String (Config.Basedir), Record_Of (Actor))
         else "");
      Lines : Natural := 0;
   begin
      for C of Text loop
         if C = LF then
            Lines := Lines + 1;
         end if;
      end loop;
      return (if Lines = 0 then 0 else Lines - 1);
   end Days_Of;
begin
   Config.Basedir := To_Unbounded_String (Ada.Command_Line.Argument (1));
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   User.UID := To_Unbounded_String ("alice");
   User.Basedir := To_Unbounded_String
     (Ada.Directories.Compose
        (Ada.Directories.Compose (To_String (Config.Basedir), "user"),
         "alice"));
   Ada.Directories.Create_Path (To_String (User.Basedir));

   Check (not Stabbypossum_Graph_Repair.Stranger_Due
            ("20261015" & LF & "20261015" & LF & "20261015"),
          "three on one day: not due");
   Check (not Stabbypossum_Graph_Repair.Stranger_Due
            ("20261015" & LF & "20261016"),
          "two on two days: not due");
   Check (Stabbypossum_Graph_Repair.Stranger_Due
            ("20261015" & LF & "20261016" & LF & "20261016" & LF),
          "three on two days: due");

   Stabbypossum_Graph_Repair.Count_Stranger
     (Config, User, Post (Lost, "https://peer.example/users/lost/followers"),
      "https://peer.example/users/other#main-key");
   Check (Days_Of (Lost) = 0, "signed by another key: not counted");

   Stabbypossum_Graph_Repair.Count_Stranger
     (Config, User, Post (Lost, "https://local.example/alice"),
      Lost & "#main-key");
   Check (Days_Of (Lost) = 0, "addressed to us, not to its followers");

   for N in 1 .. 3 loop
      Stabbypossum_Graph_Repair.Count_Stranger
        (Config, User,
         Post (Lost, "https://peer.example/users/lost/followers"),
         Lost & "#main-key");
   end loop;
   Check (Days_Of (Lost) = 3, "to its followers, signed by it: counted");

   Stabbypossum_Graph_Repair.Unfollowed (Config, User, Left);
   Stabbypossum_Graph_Repair.Count_Stranger
     (Config, User, Post (Left, "https://peer.example/users/left/followers"),
      Left & "#main-key");
   Check (Days_Of (Left) = 0, "unfollowed by the user: never counted");
   Check (not Stabbypossum_Graph_Repair.Was_Repaired (User, Lost),
          "counted is not yet repaired");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("graph repair selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Graph_Repair_Selftest;
