with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Strings.Fixed;
with GNAT.SHA256;

with Stabbypossum_FS;
with Stabbypossum_FS_Helpers;
with Stabbypossum_Log;

package body Stabbypossum_C2S_Idempotency is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_FS.Mutation_Status;
   use type Stabbypossum_FS.Bounded_Read_Status;
   use type Stabbypossum_FS_Helpers.Filesystem_Entry_Kind;

   function Join (Left, Right : String) return String is
     (Ada.Directories.Compose (Left, Right));

   function Store (Base : String) return String is
     (Join (Join (Base, "spool"), "c2s-idempotency"));
   function Expiry (Base : String) return String is
     (Join (Join (Base, "spool"), "c2s-expiry"));

   --  Only names this package made: an account id and a hex digest.
   function Safe (Name : String) return Boolean is
     (Name'Length in 1 .. 128
      and then (for all C of Name =>
                  C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_'));

   function Marker (Base, UID, Key : String) return String is
     (Join (Join (Store (Base), UID), Key));

   function Image (Value : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (Value),
                              Ada.Strings.Both));

   --  The hour a time in microseconds falls in, YYYYMMDDTHH, UTC.
   function Hour_Of (Us : Long_Long_Integer) return String is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
      use type Ada.Calendar.Time;
      At_Time : constant Ada.Calendar.Time :=
        Epoch + Duration (Us / 1_000_000);
      Text : constant String :=
        Ada.Calendar.Formatting.Image (At_Time, Time_Zone => 0);
      --  "YYYY-MM-DD HH:MM:SS"
   begin
      return Text (1 .. 4) & Text (6 .. 7) & Text (9 .. 10) & "T"
        & Text (12 .. 13);
   end Hour_Of;

   function Identity
     (UID         : String;
      Header_Key  : String;
      Method      : String;
      Path        : String;
      Body_Text   : String;
      Derive      : Boolean) return String is
   begin
      if not Safe (UID) then
         return "";
      elsif Header_Key /= "" then
         return GNAT.SHA256.Digest
           ("c2s-key" & ASCII.NUL & UID & ASCII.NUL & Header_Key);
      elsif Derive then
         return GNAT.SHA256.Digest
           ("c2s-request" & ASCII.NUL & UID & ASCII.NUL & Method & ASCII.NUL
            & Path & ASCII.NUL & GNAT.SHA256.Digest (Body_Text));
      end if;
      return "";
   end Identity;

   procedure Read
     (Base, Path : String;
      Exists     : out Boolean;
      Content    : out Unbounded_String)
   is
      Status : Stabbypossum_FS.Bounded_Read_Status;
   begin
      Stabbypossum_FS.Read_Exact_File_Under (Base, Path, 1_024, Content, Status);
      Exists := Status /= Stabbypossum_FS.Read_Not_Found;
      if Status /= Stabbypossum_FS.Read_Succeeded then
         Content := Null_Unbounded_String;
      end if;
   end Read;

   --  What a marker's content says now.
   type Reading is record
      Kind  : Decision := Fresh;
      Made  : Unbounded_String;
      Stale : Boolean := False;
   end record;

   function Read_Content
     (Content    : String;
      Generation : String;
      Now_Us     : Long_Long_Integer) return Reading
   is
      Pending : constant String := "pending ";
      Done_Word : constant String := "done ";
   begin
      if Content'Length > Pending'Length
        and then Content (Content'First .. Content'First + Pending'Length - 1)
          = Pending
      then
         if Content (Content'First + Pending'Length .. Content'Last)
           = Generation
         then
            return (Kind => In_Flight, others => <>);
         end if;
         return (Kind => Fresh, Stale => True, others => <>);
      elsif Content'Length > Done_Word'Length
        and then Content (Content'First .. Content'First + Done_Word'Length - 1)
          = Done_Word
      then
         declare
            Rest : constant String :=
              Content (Content'First + Done_Word'Length .. Content'Last);
            Space : constant Natural := Ada.Strings.Fixed.Index (Rest, " ");
         begin
            if Space > Rest'First
              and then Long_Long_Integer'Value (Rest (Space + 1 .. Rest'Last))
                > Now_Us
            then
               return (Kind => Done,
                       Made => To_Unbounded_String
                         (Rest (Rest'First .. Space - 1)),
                       Stale => False);
            end if;
         exception
            when others => null;
         end;
         return (Kind => Fresh, Stale => True, others => <>);
      end if;
      --  Unreadable: held, so a duplicate is refused rather than let in.
      return (Kind => In_Flight, others => <>);
   end Read_Content;

   function Now_Unix_Us return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
      use type Ada.Calendar.Time;
      Elapsed : constant Duration := Ada.Calendar.Clock - Epoch;
      Whole : constant Long_Long_Integer := Long_Long_Integer (Elapsed) - 1;
   begin
      return Whole * 1_000_000;
   end Now_Unix_Us;

   procedure Reserve
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String;
      Result     : out Decision;
      Made       : out Unbounded_String)
   is
      Path : constant String := Marker (Base, UID, Key);
      Pending : constant String := "pending " & Generation;
      Exists : Boolean;
      Content : Unbounded_String;
      Status : Stabbypossum_FS.Mutation_Status;
   begin
      Made := Null_Unbounded_String;
      if Key = "" or else not Safe (UID) or else not Safe (Key) then
         Result := No_Identity;
         return;
      end if;
      Read (Base, Path, Exists, Content);
      if Exists then
         declare
            Now : constant Reading :=
              Read_Content (To_String (Content), Generation, Now_Unix_Us);
         begin
            if not Now.Stale then
               Result := Now.Kind;
               Made := Now.Made;
               return;
            end if;
            --  Stale: renamed aside, so only one of two takes it.
            Stabbypossum_FS.Durable_Rename_No_Replace_Under
              (Base, Path, Path & "." & Generation & ".stale", Status);
            if Status = Stabbypossum_FS.Mutation_Succeeded then
               Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                 (Base, Path & "." & Generation & ".stale", Status);
            end if;
         end;
      end if;
      if not Stabbypossum_FS.Durable_Create_Path_Under
        (Base, Join (Store (Base), UID))
      then
         --  Nowhere to keep it: the request goes on without one.
         Result := No_Identity;
         return;
      end if;
      Stabbypossum_FS.Write_Durable_New_Spool_File_Under
        (Base, Path, Pending, Status);
      if Status = Stabbypossum_FS.Mutation_Succeeded then
         Result := Fresh;
         return;
      end if;
      --  Somebody else wrote it first: whose it is now.  Our own create
      --  failed, so a pending marker of this process is another
      --  request's, under way.
      Read (Base, Path, Exists, Content);
      if Exists and then To_String (Content) = Pending then
         Result := In_Flight;
      elsif Exists then
         declare
            Now : constant Reading :=
              Read_Content (To_String (Content), Generation, Now_Unix_Us);
         begin
            Result := (if Now.Stale then In_Flight else Now.Kind);
            Made := Now.Made;
         end;
      else
         Result := In_Flight;
      end if;
   end Reserve;

   procedure Abandon
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String)
   is
      Path : constant String := Marker (Base, UID, Key);
      Exists : Boolean;
      Content : Unbounded_String;
      Status : Stabbypossum_FS.Mutation_Status;
   begin
      if Key = "" or else not Safe (UID) or else not Safe (Key) then
         return;
      end if;
      Read (Base, Path, Exists, Content);
      if Exists and then To_String (Content) = "pending " & Generation then
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under (Base, Path, Status);
      end if;
   end Abandon;

   procedure Finish
     (Base       : String;
      Generation : String;
      UID        : String;
      Key        : String;
      Status_ID  : String;
      Now_Us     : Long_Long_Integer)
   is
      Path : constant String := Marker (Base, UID, Key);
      Until_Us : constant Long_Long_Integer := Now_Us + Keep_For_Us;
      Hour_Dir : constant String := Join (Expiry (Base), Hour_Of (Until_Us));
      Entry_Path : constant String := Join (Hour_Dir, UID & "." & Key);
      Status : Stabbypossum_FS.Mutation_Status;
   begin
      if Key = "" or else not Safe (UID) or else not Safe (Key) then
         return;
      end if;
      --  The entry first: no done marker is ever without one.
      if Stabbypossum_FS.Durable_Create_Path_Under (Base, Hour_Dir) then
         Stabbypossum_FS.Write_Durable_New_Spool_File_Under
           (Base, Entry_Path, "", Status);
      else
         Status := Stabbypossum_FS.IO_Failure;
      end if;
      if Status not in Stabbypossum_FS.Mutation_Succeeded
                     | Stabbypossum_FS.Target_Exists
      then
         Stabbypossum_Log.Warn_XULF
           (Context => "c2s.idempotency", Event => "not-kept",
            Reason => "expiry-entry-not-written",
            File => "src/storage/stabbypossum_c2s_idempotency.adb", Line => 1,
            Site => "xulf-0e8d4b62-3a91-4c7f-b5e0-9d2c6a1f7e83",
            Extra => Stabbypossum_Log.Field ("uid", UID)
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields => "uid,retry");
         Abandon (Base, Generation, UID, Key);
         return;
      end if;
      Stabbypossum_FS.Durable_Replace_Exact_Spool_File_Under
        (Base, Path, Generation,
         "done " & Status_ID & " " & Image (Until_Us), Status);
      if Status /= Stabbypossum_FS.Mutation_Succeeded then
         Abandon (Base, Generation, UID, Key);
      end if;
   end Finish;

   package Name_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   procedure Sweep
     (Base       : String;
      Generation : String;
      Now_Us     : Long_Long_Integer;
      Removed    : out Natural)
   is
      use type Ada.Calendar.Time;
      Root : constant String := Expiry (Base);
      Current : constant String := Hour_Of (Now_Us);
      Hours : Name_Sets.Set;
      Slice_Began : Ada.Calendar.Time := Ada.Calendar.Clock;

      procedure Add_Hour
        (Path : String;
         Name : String;
         Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
      is
         pragma Unreferenced (Path);
      begin
         if Kind = Stabbypossum_FS_Helpers.Entry_Directory
           and then Name'Length = Current'Length
           and then Name < Current
         then
            Hours.Include (Name);
         end if;
      end Add_Hour;

      procedure Pace is
      begin
         if Ada.Calendar.Clock - Slice_Began >= 1.0 then
            delay 1.0;
            Slice_Began := Ada.Calendar.Clock;
         end if;
      end Pace;

      --  One expiry entry: the marker goes only if it is still done and
      --  past its hour, taken by a rename only one of the sweep and a
      --  reservation can win (doc/spool-memory.md, "Removing what
      --  expired").
      procedure One (Entry_Path : String; Name : String) is
         Dot : constant Natural := Ada.Strings.Fixed.Index (Name, ".");
         Status : Stabbypossum_FS.Mutation_Status;
      begin
         if Dot > Name'First and then Dot < Name'Last then
            declare
               UID : constant String := Name (Name'First .. Dot - 1);
               Key : constant String := Name (Dot + 1 .. Name'Last);
               Path : constant String := Marker (Base, UID, Key);
               Aside : constant String := Path & "." & Generation & ".sweep";
               Exists : Boolean;
               Content : Unbounded_String;
            begin
               if Safe (UID) and then Safe (Key) then
                  Read (Base, Path, Exists, Content);
                  if Exists
                    and then Length (Content) > 5
                    and then Slice (Content, 1, 5) = "done "
                    and then Read_Content
                      (To_String (Content), Generation, Now_Us).Stale
                  then
                     Stabbypossum_FS.Durable_Rename_No_Replace_Under
                       (Base, Path, Aside, Status);
                     if Status = Stabbypossum_FS.Mutation_Succeeded then
                        Read (Base, Aside, Exists, Content);
                        if Exists
                          and then Length (Content) > 5
                          and then Slice (Content, 1, 5) = "done "
                          and then Read_Content
                            (To_String (Content), Generation, Now_Us).Stale
                        then
                           Stabbypossum_FS.Durable_Unlink_Spool_File_Under
                             (Base, Aside, Status);
                           Removed := Removed + 1;
                        else
                           --  Taken again in that instant: back, never
                           --  over a marker already there.
                           Stabbypossum_FS.Durable_Rename_No_Replace_Under
                             (Base, Aside, Path, Status);
                           if Status /= Stabbypossum_FS.Mutation_Succeeded
                           then
                              Stabbypossum_Log.Error_XULF
                                (Context => "c2s.idempotency",
                                 Event => "marker-left-aside",
                                 Reason => "taken-again-during-sweep",
                                 File =>
                                   "src/storage/stabbypossum_c2s_idempotency.adb",
                                 Line => 2,
                                 Site =>
                                   "xulf-7b3e1d95-6c20-4a48-9f8e-2d5a0c4b6e19",
                                 Extra => Stabbypossum_Log.Field ("uid", UID)
                                   & Stabbypossum_Log.Field ("path", Aside)
                                   & Stabbypossum_Log.Field
                                     ("retry", "next-sweep"),
                                 Required_Fields => "uid,path,retry");
                           end if;
                        end if;
                     end if;
                  end if;
               end if;
            end;
         end if;
         Stabbypossum_FS.Durable_Unlink_Spool_File_Under
           (Base, Entry_Path, Status);
      end One;
   begin
      Removed := 0;
      if not Ada.Directories.Exists (Root) then
         return;
      end if;
      if not Stabbypossum_FS.Scan_Immediate_Entries_Under (Root, Add_Hour'Access)
      then
         return;
      end if;
      for Hour of Hours loop
         declare
            Hour_Dir : constant String := Join (Root, Hour);
            Entries : Name_Sets.Set;
            Status : Stabbypossum_FS.Mutation_Status;

            procedure Add_Entry
              (Path : String;
               Name : String;
               Kind : Stabbypossum_FS.Filesystem_Entry_Kind)
            is
               pragma Unreferenced (Path);
            begin
               if Kind = Stabbypossum_FS_Helpers.Entry_Ordinary_File then
                  Entries.Include (Name);
               end if;
            end Add_Entry;
         begin
            if Stabbypossum_FS.Scan_Immediate_Entries_Under
              (Hour_Dir, Add_Entry'Access)
            then
               for Name of Entries loop
                  One (Join (Hour_Dir, Name), Name);
                  Pace;
               end loop;
               Stabbypossum_FS.Durable_Delete_Empty_Spool_Path_Under
                 (Base, Hour_Dir, Status);
            end if;
         end;
      end loop;
   end Sweep;

end Stabbypossum_C2S_Idempotency;
