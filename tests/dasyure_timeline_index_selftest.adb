--  The timeline index (doc/timeline-index.md): an insert costs the same in
--  a small and a large timeline, a stop between a file and its index line
--  is repaired from one listing, compaction survives a stop at each step,
--  and the cached views stay under their memory cap and are evicted least
--  recently used first.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;

with GNAT.SHA256;

with Dasyure_FS;
with Dasyure_JSON; use Dasyure_JSON;
with Dasyure_Local_Delivery; use Dasyure_Local_Delivery;
with Dasyure_Maildir;
with Dasyure_Maildir_Names;
with Dasyure_Server_Config;
with Dasyure_Storage;
with Dasyure_Timeline_Index;

procedure Dasyure_Timeline_Index_Selftest is
   use type Dasyure_Maildir.Copy_State;
   use type Dasyure_FS.Path_Probe_Status;
   use type Dasyure_Timeline_Index.Prepare_Status;
   package Maildir renames Dasyure_Maildir;
   package Names renames Dasyure_Maildir_Names;
   package Index renames Dasyure_Timeline_Index;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Label : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & Label);
      end if;
   end Check;

   function Img (N : Natural) return String is
     (Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Both));

   --  A valid order key, ascending with N.
   function Key (N : Natural) return String is
     (Ada.Strings.Fixed.Tail (Img (N), 16, '0') & "-000");

   function Bucket_For (N : Natural) return String is
     (Ada.Strings.Fixed.Tail
        (Img ((N - 1) / Maildir.Bucket_Size + 1), 4, '0'));

   function Name_At (N : Natural) return Names.Copy_Name is
     (Names.Make
        (Arrival    => Key (N),
         Posted     => "0",
         Entry_MD5  => Names.MD5 ("entry-" & Img (N)),
         Object_MD5 => Names.MD5 ("object-" & Img (N)),
         Kind       => "status",
         Version    => Key (N)));

   function Copy_At (N : Natural) return Maildir.Copy is
      Name : constant Names.Copy_Name := Name_At (N);
   begin
      return
        (State  => Maildir.New_State,
         Bucket => To_Unbounded_String (Bucket_For (N)),
         File   => To_Unbounded_String (Names.Image (Name)),
         Name   => Name);
   end Copy_At;

   function Synthetic_Listing (Count : Natural) return Maildir.Listing is
      List : Maildir.Listing;
   begin
      for N in 1 .. Count loop
         List.Copies.Append (Copy_At (N));
      end loop;
      List.Free_New := To_Unbounded_String (Bucket_For (Count + 1));
      List.Free_Cur := To_Unbounded_String ("0001");
      List.Free_Gone := To_Unbounded_String ("0001");
      List.Complete := True;
      return List;
   end Synthetic_Listing;

   function Marker_Present (Base, Root : String) return Boolean is
     (Dasyure_FS.Probe_Path_Under (Base, Root & "/index.clean")
      = Dasyure_FS.Probe_Present);

   procedure Index_Line_Counts
     (Base, Root : String;
      A_Count, Header_Count : out Natural)
   is
      A, H : Natural := 0;

      procedure Take (Line : String; Continue : out Boolean) is
      begin
         Continue := True;
         if Line = Index.Header then
            H := H + 1;
         elsif Line'Length >= 2 and then Line (Line'First) = 'A'
           and then Line (Line'First + 1) = ' '
         then
            A := A + 1;
         end if;
      end Take;

      Complete : Boolean;
   begin
      Dasyure_FS.For_Each_Line_Under
        (Base, Root & "/index", Take'Access, Complete);
      Check (Complete, "index lines readable under " & Root);
      A_Count := A;
      Header_Count := H;
   end Index_Line_Counts;

   procedure Apply_New (Target : Delivery_Target; Tag : String) is
      Projection : Dasyure_JSON.Value := Create_Object;
      Mutation   : Timeline_Mutation;
      Decode     : Decode_Status;
      Applied    : Apply_Status;
   begin
      Set_Field (Projection, "id", "status-" & Tag);
      Set_Field (Projection, "uri", "object-" & Tag);
      Set_Field (Projection, "created_at", "2026-12-17T00:00:00.000Z");
      Create_Mutation
        (Target          => Target,
         Operation       => Upsert_Operation,
         Entry_Key       => Key (500_000),
         Mutation_Key    => Key (500_000),
         Entry_ID        => "entry-" & Tag,
         Object_ID       => "object-" & Tag,
         Revision        => String'(GNAT.SHA256.Digest (Write (Projection))),
         Projection_Type => Status_Projection,
         Projection      => Projection,
         Result          => Mutation,
         Status          => Decode);
      Check (Decode = Decode_OK, "decode new mutation " & Tag);
      Apply (Target, Mutation, Applied);
      Check (Applied = Mutation_Applied,
             "insert into timeline " & Tag & " applied:"
             & Apply_Status'Image (Applied));
   end Apply_New;

   Base   : constant String := Ada.Command_Line.Argument (1);
   Config : Dasyure_Server_Config.Server_Config;
begin
   Check (Base /= "", "base argument");
   if Base = "" then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   Ada.Directories.Create_Path (Base);
   Config.Basedir := To_Unbounded_String (Base);
   Config.Baseurl := To_Unbounded_String ("https://local.example");
   Config.Host := To_Unbounded_String ("local.example");

   --  One insert in a timeline of 100 copies and of 20,000: both cost
   --  neither a listing nor a sequential read of the index.
   Dasyure_Timeline_Index.Set_Memory_Cap
     (Dasyure_Timeline_Index.Default_Memory_Cap);
   Dasyure_Timeline_Index.Forget_All;
   declare
      Password : Dasyure_Storage.Text;
      Small, Large : Dasyure_Storage.User;
   begin
      Check (Dasyure_Storage.Create_User (Config, "small", Password),
             "create small user");
      Check (Dasyure_Storage.Create_User (Config, "large", Password),
             "create large user");
      Check (Dasyure_Storage.Open_User (Config, "small", Small),
             "open small user");
      Check (Dasyure_Storage.Open_User (Config, "large", Large),
             "open large user");

      declare
         Root_Small : constant String :=
           To_String (Small.Basedir) & "/maildir-v1/home";
         Root_Large : constant String :=
           To_String (Large.Basedir) & "/maildir-v1/home";
         Ok : Boolean;
      begin
         Index.Rebuild
           (To_String (Small.Basedir), Root_Small,
            Synthetic_Listing (100), Ok);
         Check (Ok, "rebuild 100-copy timeline");
         Index.Rebuild
           (To_String (Large.Basedir), Root_Large,
            Synthetic_Listing (20_000), Ok);
         Check (Ok, "rebuild 20,000-copy timeline");
         Check (Index.Cached_Timelines = 2,
                "both synthetic timelines are cached");

         declare
            Before_Reads    : constant Natural := Index.Index_Reads;
            Before_Listings : constant Natural := Listings_Read;
         begin
            Apply_New (User_Target (Small, Home_Timeline), "small");
            Check (Index.Index_Reads = Before_Reads,
                   "small insert reads no index lines");
            Check (Listings_Read = Before_Listings,
                   "small insert reads no listing");
         end;

         declare
            Before_Reads    : constant Natural := Index.Index_Reads;
            Before_Listings : constant Natural := Listings_Read;
         begin
            Apply_New (User_Target (Large, Home_Timeline), "large");
            Check (Index.Index_Reads = Before_Reads,
                   "large insert reads no index lines");
            Check (Listings_Read = Before_Listings,
                   "large insert reads no listing");
         end;

         --  A recent entry is answered from the recent window; an old one
         --  reads the index once; an absent one is answered by the Bloom
         --  filter without opening the file.
         declare
            Copies   : Maildir.Copy_Vectors.Vector;
            Complete : Boolean;
            Before   : Natural := Index.Index_Reads;
         begin
            Index.Find_Copies
              (To_String (Large.Basedir), Root_Large,
               Entry_MD5 => Names.MD5 ("entry-" & Img (20_000)),
               Copies => Copies, Complete => Complete);
            Check (Complete and then Natural (Copies.Length) = 1,
                   "recent entry found");
            Check (Index.Index_Reads = Before,
                   "recent entry costs no index read");

            Before := Index.Index_Reads;
            Index.Find_Copies
              (To_String (Large.Basedir), Root_Large,
               Entry_MD5 => Names.MD5 ("entry-" & Img (1)),
               Copies => Copies, Complete => Complete);
            Check (Complete and then Natural (Copies.Length) = 1,
                   "old entry found");
            Check (Index.Index_Reads = Before + 1,
                   "old entry reads the index once");

            Before := Index.Index_Reads;
            Index.Find_Copies
              (To_String (Large.Basedir), Root_Large,
               Entry_MD5 => Names.MD5 ("absent-entry"),
               Copies => Copies, Complete => Complete);
            Check (Complete and then Copies.Is_Empty,
                   "absent entry answered by the Bloom filter");
            Check (Index.Index_Reads = Before,
                   "absent entry costs no index read");
         end;
      end;
   end;
   Dasyure_Timeline_Index.Checkpoint_All;
   Dasyure_Timeline_Index.Forget_All;

   --  A stop between placing a file and appending its line: the marker is
   --  gone, the next use rebuilds once from one listing, and the rebuilt
   --  index matches the folders.
   declare
      Root   : constant String := Base & "/crash-root";
      Name1  : constant Names.Copy_Name := Name_At (1);
      Name2  : constant Names.Copy_Name := Name_At (2);
      Status : Index.Prepare_Status;
      Ok     : Boolean;
   begin
      Check (Maildir.Place (Base, Root, Maildir.New_State,
                            "0001", Name1, "one"),
             "place first copy");
      Index.Prepare (Base, Root, Status);
      Check (Status = Index.Prepare_Needs_Rebuild,
             "a fresh timeline has no clean index");
      declare
         List : Maildir.Listing := Maildir.Read (Base, Root);
      begin
         Check (List.Complete and then Natural (List.Copies.Length) = 1,
                "listing before rebuild");
         Index.Rebuild (Base, Root, List, Ok);
         Check (Ok and then Marker_Present (Base, Root),
                "rebuild writes index and clean marker");
      end;

      --  The file is placed, no line appended, and the process stops.
      Index.Begin_Mutation (Base, Root, Ok);
      Check (Ok and then not Marker_Present (Base, Root),
             "a change removes the clean marker");
      Check (Maildir.Place (Base, Root, Maildir.New_State,
                            "0001", Name2, "two"),
             "place second copy without its line");
      Index.Forget (Base, Root);
      Index.Prepare (Base, Root, Status);
      Check (Status = Index.Prepare_Needs_Rebuild,
             "an index without its marker is not trusted");

      declare
         List : Maildir.Listing := Maildir.Read (Base, Root);
         A_Count, H_Count : Natural;
         Copies : Maildir.Copy_Vectors.Vector;
         Complete : Boolean;
      begin
         Check (List.Complete and then Natural (List.Copies.Length) = 2,
                "listing sees both copies");
         Index.Rebuild (Base, Root, List, Ok);
         Check (Ok and then Marker_Present (Base, Root),
                "rebuild after missing line");
         Index_Line_Counts (Base, Root, A_Count, H_Count);
         Check (A_Count = 2 and then H_Count = 1,
                "rebuilt index names both copies once");
         Index.Find_Copies
           (Base, Root, Entry_MD5 => To_String (Name2.Entry_MD5),
            Copies => Copies, Complete => Complete);
         Check (Complete and then Natural (Copies.Length) = 1,
                "rebuilt index finds the copy whose line was lost");

         --  A normal mutation appends its line; the checkpoint fsyncs it
         --  and restores the marker; a later use loads it as clean.
         declare
            Name3 : constant Names.Copy_Name := Name_At (3);
         begin
            Index.Begin_Mutation (Base, Root, Ok);
            Check (Ok, "begin normal mutation");
            Check (Maildir.Place (Base, Root, Maildir.New_State,
                                  "0001", Name3, "three"),
                   "place third copy");
            Index.Record_Place
              (Base, Root, Maildir.New_State, "0001", Name3, Ok);
            Check (Ok, "append third line");
            Index.Finish_Mutation (Base, Root, Ok);
            Check (Ok and then not Marker_Present (Base, Root),
                   "mutation stays dirty until checkpoint");
            Index.Checkpoint_All;
            Check (Marker_Present (Base, Root),
                   "checkpoint writes the clean marker");
            Index.Prepare (Base, Root, Status);
            Check (Status = Index.Prepare_Ready,
                   "checkpointed index is clean");
            Index.Find_Copies
              (Base, Root, Entry_MD5 => To_String (Name3.Entry_MD5),
               Copies => Copies, Complete => Complete);
            Check (Complete and then Natural (Copies.Length) = 1,
                   "loaded index finds the new copy");
         end;
      end;
   end;

   --  Compaction: when removed lines pass half the live copies, the
   --  worker rewrites the live copies as index.new and replaces the
   --  index; a stop before the rename, after the rename and before the
   --  marker, or after it, leaves a state the next use recovers from.
   declare
      Root   : constant String := Base & "/compact-root";
      Status : Index.Prepare_Status;
      Ok     : Boolean;
   begin
      for N in 1 .. 6 loop
         Check (Maildir.Place (Base, Root, Maildir.New_State,
                               "0001", Name_At (N), "copy" & Img (N)),
                "place compaction copy" & Natural'Image (N));
      end loop;
      declare
         List : Maildir.Listing := Maildir.Read (Base, Root);
      begin
         Index.Rebuild (Base, Root, List, Ok);
         Check (Ok, "rebuild compaction timeline");
      end;

      --  Remove four of six: eight removed lines pass half of two live.
      Index.Begin_Mutation (Base, Root, Ok);
      Check (Ok, "begin compaction mutation");
      for N in 1 .. 4 loop
         declare
            Item : constant Maildir.Copy := Copy_At (N);
         begin
            Check (Maildir.Remove (Base, Root, Item), "remove compaction copy");
            Index.Record_Remove (Base, Root, Item, Ok);
            Check (Ok, "record removal" & Natural'Image (N));
         end;
      end loop;
      Index.Finish_Mutation (Base, Root, Ok);
      Check (Ok and then Marker_Present (Base, Root),
             "compaction writes the clean marker");
      declare
         A_Count, H_Count : Natural;
      begin
         Index_Line_Counts (Base, Root, A_Count, H_Count);
         Check (A_Count = 2 and then H_Count = 1,
                "compacted index holds only the two live copies");
      end;

      --  A stop before the rename leaves the old index beside index.new
      --  and no marker; a stop after the rename leaves the compact index
      --  and no marker; a stop after the marker leaves a clean index.
      for Stage in 1 .. 3 loop
         declare
            Stage_Root : constant String :=
              Base & "/compact-stage-" & Img (Stage);
            Compact : Unbounded_String :=
              To_Unbounded_String (Index.Header & ASCII.LF);
            Copies : Maildir.Copy_Vectors.Vector;
            Complete : Boolean;
         begin
            for N in 1 .. 5 loop
               Check (Maildir.Place (Base, Stage_Root, Maildir.New_State,
                                     "0001", Name_At (N), "stage" & Img (N)),
                      "place stage copy");
            end loop;
            declare
               List : Maildir.Listing := Maildir.Read (Base, Stage_Root);
               Removed : Boolean := False;
            begin
               Index.Rebuild (Base, Stage_Root, List, Ok);
               Check (Ok, "rebuild stage timeline");
               --  Remove entry-1 through the normal path: removed lines
               --  stay at half the live copies, so no compaction happens
               --  and the timeline is left dirty as compaction finds it.
               Index.Begin_Mutation (Base, Stage_Root, Ok);
               for C of List.Copies loop
                  exit when Removed;
                  if To_String (C.Name.Entry_MD5) = Names.MD5 ("entry-1")
                  then
                     Removed := True;
                     Check (Maildir.Remove (Base, Stage_Root, C),
                            "remove stage copy");
                     Index.Record_Remove (Base, Stage_Root, C, Ok);
                     Check (Ok, "record stage removal");
                  end if;
               end loop;
               Check (Removed, "found stage copy to remove");
               Index.Finish_Mutation (Base, Stage_Root, Ok);
               Check (Ok and then not Marker_Present (Base, Stage_Root),
                     "stage timeline is dirty");
               declare
                  Live : constant Maildir.Listing :=
                    Maildir.Read (Base, Stage_Root);
               begin
                  Check (Live.Complete and then Natural (Live.Copies.Length) = 4,
                        "stage timeline keeps four live copies");
                  for C of Live.Copies loop
                     Append (Compact,
                             "A " & To_String (C.File) & " "
                             & Maildir.State_Folder (C.State) & " "
                             & To_String (C.Bucket) & ASCII.LF);
                  end loop;
               end;
               Index.Forget (Base, Stage_Root);

               case Stage is
                  when 1 =>
                     --  index.new written, rename not done.
                     Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
                              (Base, Stage_Root & "/index.new",
                               To_String (Compact), Overwrite => True),
                            "write stage index.new");
                     Index.Prepare (Base, Stage_Root, Status);
                     Check (Status = Index.Prepare_Needs_Rebuild,
                           "stop before rename is rebuilt");
                  when 2 =>
                     --  rename done, clean marker not written.
                     Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
                              (Base, Stage_Root & "/index",
                               To_String (Compact), Overwrite => True),
                            "write stage compact index");
                     Index.Prepare (Base, Stage_Root, Status);
                     Check (Status = Index.Prepare_Needs_Rebuild,
                           "stop after rename before marker is rebuilt");
                  when others =>
                     --  clean marker written.
                     Check (Dasyure_FS.Write_Durable_Exact_Storage_File_Under
                              (Base, Stage_Root & "/index",
                               To_String (Compact), Overwrite => True)
                            and then
                            Dasyure_FS.Write_Durable_Exact_Storage_File_Under
                              (Base, Stage_Root & "/index.clean",
                               "1", Overwrite => True),
                            "write clean stage index and marker");
                     Index.Prepare (Base, Stage_Root, Status);
                     Check (Status = Index.Prepare_Ready,
                           "clean compact index needs no rebuild");
               end case;

               if Status /= Index.Prepare_Ready then
                  List := Maildir.Read (Base, Stage_Root);
                  Check (List.Complete,
                         "stage listing complete after stop");
                  Index.Rebuild (Base, Stage_Root, List, Ok);
                  Check (Ok and then Marker_Present (Base, Stage_Root),
                         "recovery rebuild writes clean marker");
               end if;

               Index.Find_Copies
                 (Base, Stage_Root, Entry_MD5 => Names.MD5 ("entry-1"),
                  Copies => Copies, Complete => Complete);
               Check (Complete and then Copies.Is_Empty,
                     "recovered index forgets the removed copy");
               Index.Find_Copies
                 (Base, Stage_Root, Entry_MD5 => Names.MD5 ("entry-2"),
                  Copies => Copies, Complete => Complete);
               Check (Complete and then Natural (Copies.Length) = 1,
                     "recovered index keeps the live copy");
            end;
         end;
      end loop;
   end;

   --  The cap: more timelines than fit are kept least-recently-used
   --  first, and eviction checkpoints the victim before dropping it.
   Dasyure_Timeline_Index.Forget_All;
   Dasyure_Timeline_Index.Set_Memory_Cap
     (Dasyure_Timeline_Index.Default_Memory_Cap);
   declare
      Root_A : constant String := Base & "/cap-a";
      Root_B : constant String := Base & "/cap-b";
      Root_C : constant String := Base & "/cap-c";
      Ok     : Boolean;
      Size_A : Natural;
      Cap    : Natural;
      Status : Index.Prepare_Status;
      Copies : Maildir.Copy_Vectors.Vector;
      Complete : Boolean;
   begin
      Index.Rebuild (Base, Root_A, Synthetic_Listing (1), Ok);
      Check (Ok, "rebuild cap A");
      Size_A := Index.Cached_Bytes;
      Check (Size_A > 0, "cached timeline has a positive size");
      Index.Forget_All;
      Check (Index.Cached_Bytes = 0 and then Index.Cached_Timelines = 0,
             "forget all empties the cache");

      Cap := Size_A * 2;
      Index.Set_Memory_Cap (Cap);
      Index.Rebuild (Base, Root_A, Synthetic_Listing (1), Ok);
      delay 0.02;
      Index.Rebuild (Base, Root_B, Synthetic_Listing (1), Ok);
      Check (Index.Cached_Timelines = 2 and then Index.Cached_Bytes <= Cap,
             "two timelines fit under the cap");
      --  Mark B dirty (no clean marker), then touch A so B is the least
      --  recently used victim when C is added.
      Index.Begin_Mutation (Base, Root_B, Ok);
      Check (Ok and then not Marker_Present (Base, Root_B),
             "cap B is dirty before eviction");
      delay 0.02;
      Index.Prepare (Base, Root_A, Status);
      Check (Status = Index.Prepare_Ready, "touch cap A");
      delay 0.02;
      Index.Rebuild (Base, Root_C, Synthetic_Listing (1), Ok);
      Check (Ok, "rebuild cap C");
      Check (Index.Cached_Timelines = 2 and then Index.Cached_Bytes <= Cap,
             "adding a third evicts the oldest and stays under the cap");
      Check (Marker_Present (Base, Root_B),
             "evicted timeline is checkpointed with its clean marker");
      Index.Find_Copies
        (Base, Root_A, Entry_MD5 => Names.MD5 ("entry-1"),
         Copies => Copies, Complete => Complete);
      Check (Complete, "recently used A stays cached");
      Index.Find_Copies
        (Base, Root_C, Entry_MD5 => Names.MD5 ("entry-1"),
         Copies => Copies, Complete => Complete);
      Check (Complete, "new C stays cached");
      Index.Find_Copies
        (Base, Root_B, Entry_MD5 => Names.MD5 ("entry-1"),
         Copies => Copies, Complete => Complete);
      Check (not Complete, "least recently used B was evicted");

      Index.Set_Memory_Cap (Dasyure_Timeline_Index.Default_Memory_Cap);
      Index.Forget_All;
   end;

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("timeline index selftest ok");
   else
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_Timeline_Index_Selftest;
