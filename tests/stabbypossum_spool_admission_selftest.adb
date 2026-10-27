--  The limit on what may wait at the door counts what has come in and is
--  not yet checked, not what this instance holds back on purpose: with
--  more than the limit waiting in tarpit, a delivery is still taken; with
--  as many waiting in validation, it is turned away as before.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Text_IO;

with Stabbypossum_JSON; use Stabbypossum_JSON;
with Stabbypossum_Queue_Publisher;
with Stabbypossum_Sanitization_Helpers;

procedure Stabbypossum_Spool_Admission_Selftest is
   use type Stabbypossum_Queue_Publisher.Verified_Input_Status;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   Limit : constant Natural :=
     Stabbypossum_Sanitization_Helpers.Max_Global_Acquired_Files;

   --  Limit + 1 control files under Base/spool/p-g/<State>, a hundred
   --  to a folder.
   procedure Fill (Base, State : String) is
      Root : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Base, "spool"), "p-g"), State);
   begin
      for N in 0 .. Limit loop
         declare
            Folder : constant String :=
              Ada.Directories.Compose
                (Root, "20261027T" & Ada.Strings.Fixed.Tail
                   (Ada.Strings.Fixed.Trim (Natural'Image (1000 + N / 100),
                                            Ada.Strings.Both), 4) & "Z");
            Shard : constant String := Ada.Directories.Compose (Folder, "0");
            Name  : constant String :=
              "17930" & Ada.Strings.Fixed.Tail
                (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both),
                 11, '0') & "-000.json";
            File : Ada.Text_IO.File_Type;
         begin
            if N mod 100 = 0 then
               Ada.Directories.Create_Path (Shard);
            end if;
            Ada.Text_IO.Create (File, Ada.Text_IO.Out_File,
                                Ada.Directories.Compose (Shard, Name));
            Ada.Text_IO.Close (File);
         end;
      end loop;
   end Fill;

   function Publish (Base, Activity : String)
     return Stabbypossum_Queue_Publisher.Verified_Input_Status
   is
      Request : Stabbypossum_JSON.Value := Create_Object;
      Status  : Stabbypossum_Queue_Publisher.Verified_Input_Status;
   begin
      Set_Field (Request, "method", "POST");
      Set_Field (Request, "uri", "/inbox");
      Set_Field (Request, "path", "/inbox");
      Set_Field (Request, "host", "local.example");
      Set_Field (Request, "date", "Tue, 27 Oct 2026 12:00:00 GMT");
      Set_Field (Request, "digest", "SHA-256=test");
      Set_Field (Request, "content-type", "application/activity+json");
      Set_Field (Request, "accept", "application/activity+json");
      Stabbypossum_Queue_Publisher.Publish_Verified_Input
        (Base            => Base,
         UID             => "",
         Raw_Body        =>
           "{""type"":""Create"",""id"":""" & Activity & ""","
           & """actor"":""https://remote.example/users/alice""}",
         Request         => Request,
         Verified_Key_ID => "https://remote.example/users/alice#main-key",
         Activity_ID     => Activity,
         Status          => Status);
      return Status;
   end Publish;

   Held    : constant String :=
     Ada.Directories.Compose (Ada.Command_Line.Argument (1), "held");
   Pending : constant String :=
     Ada.Directories.Compose (Ada.Command_Line.Argument (1), "pending");
begin
   Ada.Directories.Create_Path (Held);
   Fill (Held, "tarpit");
   Check (Publish (Held, "https://remote.example/a/1")
            = Stabbypossum_Queue_Publisher.Input_Published,
          "tarpit beyond the limit: a delivery is still taken");

   Ada.Directories.Create_Path (Pending);
   Fill (Pending, "validation");
   Check (Publish (Pending, "https://remote.example/a/2")
            = Stabbypossum_Queue_Publisher.Input_Global_Full,
          "validation beyond the limit: a delivery is turned away");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("spool admission selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Spool_Admission_Selftest;
