--  The register of dead instances: a failure only suspects, an answer
--  forgives, and death needs the threshold.  Time is moved by writing an
--  older first failure into the suspect's file, the way the smoke test
--  backdates its markers.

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

   Listed : Natural := 0;

begin
   if Ada.Directories.Exists (Base & "/dead-instance") then
      Ada.Directories.Delete_Tree (Base & "/dead-instance");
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
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "four days of silence kills");
   Check (Stabbypossum_Dead_Instances.Is_Dead (Host), "dead by bare host too");
   Check (not Ada.Directories.Exists (Suspect), "the suspicion moved to dead");

   --  An answer does not raise the dead; only the three ways do.
   Stabbypossum_Dead_Instances.Record_Answer (URL);
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "an answer raises nobody");

   declare
      procedure Count (Item : Stabbypossum_Dead_Instances.Dead_Host) is
      begin
         Listed := Listed + 1;
         Check (Ada.Strings.Unbounded.To_String (Item.Host) = Host,
                "listed host");
         Check (Ada.Strings.Unbounded.To_String (Item.Authority)
                  = "gone.example:8443", "listed authority keeps the port");
         Check (Ada.Strings.Unbounded.To_String (Item.Reason) = "http-502",
                "listed reason");
         Check (Item.Failures = 6, "listed failures");
      end Count;
   begin
      Check (Stabbypossum_Dead_Instances.Scan_Dead (Count'Access), "scan reads");
      Check (Listed = 1, "one dead host listed");
   end;

   --  One line a day, however much was meant for it.
   Check (Stabbypossum_Dead_Instances.Should_Log_Drop (Host), "first drop logs");
   Check (not Stabbypossum_Dead_Instances.Should_Log_Drop (URL),
          "second drop the same day is quiet");

   --  Raised, then declared dead by hand.
   Check (Stabbypossum_Dead_Instances.Resurrect (URL, "selftest"), "resurrect");
   Check (not Stabbypossum_Dead_Instances.Is_Dead (URL), "raised is alive");
   Check (not Stabbypossum_Dead_Instances.Resurrect (URL, "selftest"),
          "raising the living is not a resurrection");
   Check (Stabbypossum_Dead_Instances.Declare_Dead (Host, "administrator"),
          "declare dead");
   Check (Stabbypossum_Dead_Instances.Is_Dead (URL), "declared is dead");

   --  The bypass is the calling task's alone.
   Check (not Stabbypossum_Dead_Instances.Bypassed, "no bypass by default");
   Stabbypossum_Dead_Instances.Set_Bypass (True);
   Check (Stabbypossum_Dead_Instances.Bypassed, "bypass set");
   Stabbypossum_Dead_Instances.Set_Bypass (False);

   --  The weekly marker.
   Stabbypossum_Dead_Instances.Note_Probe;
   Check (Stabbypossum_Dead_Instances.Seconds_Since_Probe < 60,
          "probe just noted");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("dead instances selftest OK");
   else
      Ada.Text_IO.Put_Line
        ("dead instances selftest FAILED:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Stabbypossum_Dead_Instances_Selftest;
