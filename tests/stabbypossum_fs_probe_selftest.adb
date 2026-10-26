with Ada.Command_Line;
with Ada.Directories;
with Ada.Text_IO;

with Stabbypossum_FS;
with Stabbypossum_FS_Helpers;

procedure Stabbypossum_FS_Probe_Selftest is
   use type Stabbypossum_FS_Helpers.Migration_Handoff_State;
   use type Stabbypossum_FS_Helpers.Path_Probe_Status;
   use type Stabbypossum_FS_Helpers.Filesystem_Entry_Kind;

   Root : constant String :=
     (if Ada.Command_Line.Argument_Count = 1
      then Ada.Command_Line.Argument (1)
      else "");
   Present_Path : constant String :=
     (if Root = "" then "/invalid" else Ada.Directories.Compose (Root, "present"));
   Missing_Path : constant String :=
     (if Root = "" then "/invalid" else Ada.Directories.Compose (Root, "missing"));
   Indeterminate_Errors : constant array (Positive range <>) of Integer :=
     [1, 5, 13, 116];
begin
   pragma Assert (Root /= "");
   pragma Assert
     (Stabbypossum_FS_Helpers.Classify_Path_Probe (True, 5) =
        Stabbypossum_FS_Helpers.Probe_Present);
   pragma Assert
     (Stabbypossum_FS_Helpers.Classify_Path_Probe
        (False, Stabbypossum_FS_Helpers.Posix_ENOENT) =
        Stabbypossum_FS_Helpers.Probe_Missing);
   pragma Assert
     (Stabbypossum_FS_Helpers.Classify_Path_Probe
        (False, Stabbypossum_FS_Helpers.Posix_ENOTDIR) =
        Stabbypossum_FS_Helpers.Probe_Missing);
   for Error of Indeterminate_Errors loop
      pragma Assert
        (Stabbypossum_FS_Helpers.Classify_Path_Probe (False, Error) =
           Stabbypossum_FS_Helpers.Probe_Indeterminate);
   end loop;
   pragma Assert
     (not Stabbypossum_FS_Helpers.Probe_May_Be_Treated_As_Missing
        (Stabbypossum_FS_Helpers.Probe_Indeterminate));

   pragma Assert
     (not Stabbypossum_FS_Helpers.Migration_Source_Can_Retire (False));
   pragma Assert
     (Stabbypossum_FS_Helpers.Migration_Source_Can_Retire (True));
   pragma Assert
     (Stabbypossum_FS_Helpers.Migration_Handoff_Observation
        (Destination_Durable => False, Source_Retired => False) =
        Stabbypossum_FS_Helpers.Migration_Source_Only);
   pragma Assert
     (Stabbypossum_FS_Helpers.Migration_Handoff_Observation
        (Destination_Durable => True, Source_Retired => False) =
        Stabbypossum_FS_Helpers.Migration_Both);
   pragma Assert
     (Stabbypossum_FS_Helpers.Migration_Handoff_Observation
        (Destination_Durable => True, Source_Retired => True) =
        Stabbypossum_FS_Helpers.Migration_Destination_Only);

   pragma Assert
     (Stabbypossum_FS.Probe_Path_Under (Root, Root) =
        Stabbypossum_FS.Probe_Present);
   pragma Assert
     (Stabbypossum_FS.Write_Text_File_Under
        (Root, Present_Path, "present", Overwrite => False));
   pragma Assert
     (Stabbypossum_FS.Probe_Path_Under (Root, Present_Path) =
        Stabbypossum_FS.Probe_Present);
   pragma Assert
     (Stabbypossum_FS.Probe_Path_Under (Root, Missing_Path) =
        Stabbypossum_FS.Probe_Missing);
   pragma Assert
     (Stabbypossum_FS.Probe_Path_Under (Root, "/outside-probe-selftest") =
        Stabbypossum_FS.Probe_Indeterminate);
   pragma Assert
     (Stabbypossum_FS.Delete_Line_Under (Root, Missing_Path, "irrelevant"));
   pragma Assert (Stabbypossum_FS.Delete_File_Under (Root, Missing_Path));

   --  A listing goes on when an entry goes away while it is read: the
   --  spool's tmp files are renamed away all the time, and one of them
   --  used to fail the whole listing.
   declare
      Folder : constant String := Ada.Directories.Compose (Root, "scan");
      Seen_Files, Seen_Dirs : Natural := 0;
      Removed : Boolean := False;

      procedure Take
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Name);
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory then
            Seen_Dirs := Seen_Dirs + 1;
         elsif Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File then
            pragma Assert (Ada.Directories.Exists (Path));
            Seen_Files := Seen_Files + 1;
            if not Removed then
               Removed := True;
               for Other of String'("abc") loop
                  declare
                     Other_Path : constant String :=
                       Ada.Directories.Compose (Folder, [Other]);
                  begin
                     if Other_Path /= Path then
                        Ada.Directories.Delete_File (Other_Path);
                     end if;
                  end;
               end loop;
            end if;
         end if;
      end Take;

      procedure Count (Path : String) is
         pragma Unreferenced (Path);
      begin
         Seen_Files := Seen_Files + 1;
      end Count;
   begin
      Ada.Directories.Create_Path (Ada.Directories.Compose (Folder, "d"));
      for Name of String'("abc") loop
         pragma Assert
           (Stabbypossum_FS.Write_Text_File_Under
              (Root, Ada.Directories.Compose (Folder, [Name]), "x",
               Overwrite => False));
      end loop;
      pragma Assert
        (Stabbypossum_FS.Scan_Immediate_Entries_Under (Folder, Take'Access));
      pragma Assert (Seen_Files = 1 and then Seen_Dirs = 1);
      Seen_Files := 0;
      pragma Assert
        (Stabbypossum_FS.Scan_Immediate_Files_Under (Folder, Count'Access));
      pragma Assert (Seen_Files = 1);
      Seen_Files := 0;
      pragma Assert
        (Stabbypossum_FS.Scan_Immediate_Subdirectories_Under
           (Folder, Count'Access));
      pragma Assert (Seen_Files = 1);
   end;

   Ada.Text_IO.Put_Line ("filesystem probe selftest: PASS");
end Stabbypossum_FS_Probe_Selftest;
