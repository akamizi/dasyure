--  The register of dead instances: a failure only suspects, an answer
--  forgives, and a "Missing Host" row needs the threshold.  Time is moved by writing an
--  older first failure into the suspect's file, the way the smoke test
--  backdates its markers.

with Stabbypossum_Policy_Reasons;
with Ada.Command_Line;
with Ada.Calendar;
with Ada.Calendar.Conversions;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Interfaces.C;

with GNAT.MD5;

with Stabbypossum_Dead_Instances;
with Stabbypossum_Server_Config;

procedure Stabbypossum_Dead_Instances_Selftest is

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL " & Label);
      end if;
   end Check;

   Base : constant String :=
     (if Ada.Command_Line.Argument_Count >= 1
      then Ada.Command_Line.Argument (1)
      else Ada.Directories.Compose
        (Ada.Directories.Compose (Ada.Directories.Current_Directory, "obj"),
         "dead-instances-selftest-root"));

   URL  : constant String := "https://Gone.Example:8443/inbox";
   Host : constant String := "gone.example";

   Suspect : constant String :=
     Base & "/dead-instance/suspect/" & GNAT.MD5.Digest (Host) & ".json";

   function Now return Natural is
     (Natural
        (Interfaces.C.long'
           (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock))));

   function Image (Value : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (Value), Ada.Strings.Both));

   --  A suspicion opened Days_Ago days ago.
   procedure Backdate (Days_Ago : Natural) is
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Suspect);
      Ada.Text_IO.Put
        (File,
         "{""schema"":1,""host"":""" & Host & """,""authority"":"""
         & "gone.example:8443"",""first_failure"":"
         & Image (Now - Days_Ago * 86_400) & ",""last_failure"":"
         & Image (Now - Days_Ago * 86_400) & ",""failures"":5,"
         & """last_reason"":""timeout""}");
      Ada.Text_IO.Close (File);
   end Backdate;

   Row : constant String :=
     Base & "/policy/" & GNAT.MD5.Digest (Host) & ".json";

   function Content (Path : String) return String is
      File : Ada.Text_IO.File_Type;
      Text : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (File) loop
         Ada.Strings.Unbounded.Append (Text, Ada.Text_IO.Get_Line (File));
      end loop;
      Ada.Text_IO.Close (File);
      return Ada.Strings.Unbounded.To_String (Text);
   end Content;

   function Has (Path, Part : String) return Boolean is
     (Ada.Directories.Exists (Path)
      and then Ada.Strings.Fixed.Index (Content (Path), Part) > 0);

   Config : Stabbypossum_Server_Config.Server_Config;

begin
   if Ada.Directories.Exists (Base & "/dead-instance") then
      Ada.Directories.Delete_Tree (Base & "/dead-instance");
   end if;
   if Ada.Directories.Exists (Base & "/policy") then
      Ada.Directories.Delete_Tree (Base & "/policy");
   end if;
   Ada.Directories.Create_Path (Base);

   --  Before Configure nothing is dead and nothing is written.
   Stabbypossum_Dead_Instances.Record_Failure (URL, "timeout");
   Check (not Ada.Directories.Exists (Suspect), "unconfigured records nothing");

   Stabbypossum_Dead_Instances.Configure (Base, 3);
   Check (Stabbypossum_Dead_Instances.Host_Of (URL) = Host, "host normalized");

   --  One failure suspects; it does not kill.
   Stabbypossum_Dead_Instances.Record_Failure (URL, "timeout");
   Check (Ada.Directories.Exists (Suspect), "first failure opens a suspicion");
   Check (not Stabbypossum_Dead_Instances.Is_Dead (URL), "one failure is not death");

   --  Any answer forgives.
   Stabbypossum_Dead_Instances.Record_Answer (URL);
   Check (not Ada.Directories.Exists (Suspect), "an answer ends the suspicion");

   --  Two days of silence: still only suspected.
   Ada.Directories.Create_Path (Base & "/dead-instance/suspect");
   Backdate (2);
   Stabbypossum_Dead_Instances.Record_Failure (URL, "tls-error");
   Check (not Stabbypossum_Dead_Instances.Is_Dead (URL), "two days is not three");

   --  Four days: dead.
   Backdate (4);
   Stabbypossum_Dead_Instances.Record_Failure (URL, "http-502");
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "four days of silence: missing");
   Check (Stabbypossum_Dead_Instances.Is_Dead (Host), "missing by bare host too");
   Check (not Ada.Directories.Exists (Suspect), "the suspicion is done with");
   Check (Has (Row, Stabbypossum_Policy_Reasons.Id
                      (Stabbypossum_Policy_Reasons.Missing_Host))
            and then Has (Row, "protocol-check"),
          "a Missing Host row, written as the admin would");

   --  An answer does not remove the row; only somebody removing it does.
   Stabbypossum_Dead_Instances.Record_Answer (URL);
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "an answer removes no row");

   --  One line a day, however much was meant for it.
   Check (Stabbypossum_Dead_Instances.Should_Log_Drop (Host), "first drop logs");
   Check (not Stabbypossum_Dead_Instances.Should_Log_Drop (URL),
          "second drop the same day is quiet");

   --  Removed by hand: reachable again.
   Ada.Directories.Delete_File (Row);
   Check (not Stabbypossum_Dead_Instances.Is_Dead (URL), "row removed, host back");

   --  A row of another kind stands: the threshold does not replace it.
   declare
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Row);
      Ada.Text_IO.Put
        (File,
         "{""schema"":1,""target"":""" & Host & """,""reason"":""Spam"","
         & """origin"":""hand"",""resurrected"":false,""created"":"
         & Image (Now) & ",""changed"":" & Image (Now) & "}");
      Ada.Text_IO.Close (File);
   end;
   Backdate (4);
   Stabbypossum_Dead_Instances.Record_Failure (URL, "timeout");
   Check (Has (Row, """Spam""") and then not Has (Row, "Missing Host"),
          "a standing row is never replaced");
   Check (not Stabbypossum_Dead_Instances.Is_Dead (URL), "a Spam row is not missing");
   Ada.Directories.Delete_File (Row);

   --  The old register's dead folder becomes rows, and goes.
   Ada.Directories.Create_Path (Base & "/dead-instance/dead");
   declare
      File : Ada.Text_IO.File_Type;
   begin
      Ada.Text_IO.Create
        (File, Ada.Text_IO.Out_File,
         Base & "/dead-instance/dead/" & GNAT.MD5.Digest (Host) & ".json");
      Ada.Text_IO.Put
        (File,
         "{""schema"":1,""host"":""" & Host & """,""last_reason"":""timeout""}");
      Ada.Text_IO.Close (File);
   end;
   Stabbypossum_Dead_Instances.Migrate (Config);
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "a migrated dead host is missing");
   Check (not Ada.Directories.Exists (Base & "/dead-instance/dead"),
          "the dead folder is gone");

   --  The bypass is the calling task's alone.
   Check (not Stabbypossum_Dead_Instances.Bypassed, "no bypass by default");
   Stabbypossum_Dead_Instances.Set_Bypass (True);
   Check (Stabbypossum_Dead_Instances.Bypassed, "bypass set");
   Stabbypossum_Dead_Instances.Set_Bypass (False);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("dead instances selftest OK");
   else
      Ada.Text_IO.Put_Line
        ("dead instances selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Dead_Instances_Selftest;
