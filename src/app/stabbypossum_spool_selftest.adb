with Ada.Environment_Variables;
with Ada.Directories;
with Ada.Strings.Unbounded;

with GNAT.SHA256;
with Interfaces;
with Stabbypossum_JSON;

with Stabbypossum_Durable_Spool.V2;
with Stabbypossum_FS;
with Stabbypossum_Spool_Envelope;
with Stabbypossum_Spool_Envelope_Helpers;
with Stabbypossum_Spool_Helpers;
with Stabbypossum_Spool_IO.V2;
with Stabbypossum_Spool_V2_Runtime;

package body Stabbypossum_Spool_Selftest is
   use Ada.Strings.Unbounded;
   use type Stabbypossum_JSON.Value_Kind;
   use type Stabbypossum_Durable_Spool.V2.Business_Claim_Status;
   use type Stabbypossum_Durable_Spool.V2.Completion_Status;
   use type Stabbypossum_Durable_Spool.V2.Publication_Status;
   use type Stabbypossum_Spool_Envelope.Envelope_Status;
   use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
   use type Stabbypossum_Spool_Envelope_Helpers.Queue_Scope;

   function Run (Base : String) return Boolean is
      Rename_Fault_Spool_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose
             (Ada.Directories.Compose (Base, "spool"),
              "fs-rename-fault-selftest"),
           "guarded-spool.json");
      Rename_Fault_Storage_Path : constant String :=
        Ada.Directories.Compose
          (Ada.Directories.Compose (Base, "fs-rename-fault-selftest"),
           "guarded-storage.json");

      function Envelope_Tests return Boolean is
         Output_Item : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Read
             ("{""type"":""output"",""message"":{},""ntid"":""old"","
              & """retries"":2,""keyid"":""https://local/user"","
              & """seckey"":""PRIVATE""}");
         Input_Item : constant Stabbypossum_JSON.Value :=
           Stabbypossum_JSON.Read
             ("{""type"":""input"",""message"":{},""req"":{""method"":""POST"","
              & """signature"":""reusable-signature""}}");
         Encoded : Unbounded_String;
         Envelope : Stabbypossum_Spool_Envelope.Decoded_Envelope;
         Envelope_Status : Stabbypossum_Spool_Envelope.Envelope_Status;
         Data : Stabbypossum_JSON.Value;
         Req : Stabbypossum_JSON.Value;
      begin
         Stabbypossum_Spool_Envelope.Encode
           (Output_Item,
            Stabbypossum_Spool_Envelope_Helpers.Global_Scope,
            "uriel",
            "",
            Encoded,
            Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Envelope_OK
           or else Ada.Strings.Unbounded.Index (Encoded, "PRIVATE") /= 0
           or else Ada.Strings.Unbounded.Index (Encoded, "seckey") /= 0
         then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Decode
           (To_String (Encoded), Envelope, Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Envelope_OK
           or else not Stabbypossum_Spool_Envelope.Is_Valid (Envelope)
           or else Stabbypossum_Spool_Envelope.UID (Envelope) /= "uriel"
           or else Stabbypossum_Spool_Envelope.Kind (Envelope) /=
             Stabbypossum_Spool_Envelope_Helpers.Output_Job
           or else Stabbypossum_Spool_Envelope.Scope (Envelope) /=
             Stabbypossum_Spool_Envelope_Helpers.Global_Scope
         then
            return False;
         end if;

         Data := Stabbypossum_Spool_Envelope.Legacy_Item (Envelope);
         if Stabbypossum_JSON.Has_Field (Data, "seckey")
           or else Stabbypossum_JSON.Has_Field (Data, "ntid")
           or else Stabbypossum_JSON.Has_Field (Data, "retries")
         then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Encode
           (Input_Item,
            Stabbypossum_Spool_Envelope_Helpers.User_Scope,
            "uriel",
            "",
            Encoded,
            Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Unverified_Input then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Encode
           (Input_Item,
            Stabbypossum_Spool_Envelope_Helpers.User_Scope,
            "uriel",
            "https://remote.example/user#main-key",
            Encoded,
            Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Envelope_OK
           or else Ada.Strings.Unbounded.Index
             (Encoded, "reusable-signature") /= 0
         then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Decode
           (To_String (Encoded), Envelope, Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Envelope_OK
           or else Stabbypossum_Spool_Envelope.Verified_Key_ID (Envelope) /=
             "https://remote.example/user#main-key"
         then
            return False;
         end if;

         Data := Stabbypossum_Spool_Envelope.Legacy_Item (Envelope);
         Req := Stabbypossum_JSON.Field (Data, "req");
         if Stabbypossum_JSON.Kind (Req) /= Stabbypossum_JSON.Object_Value then
            return False;
         end if;

         if Stabbypossum_JSON.Has_Field (Req, "signature")
           or else String'(Stabbypossum_JSON.Get (Stabbypossum_JSON.Field (Req, "method"))) /= "POST"
         then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Encode
           (Input_Item,
            Stabbypossum_Spool_Envelope_Helpers.Global_Scope,
            "",
            "https://remote.example/user#main-key",
            Encoded,
            Envelope_Status);
         if Envelope_Status /= Stabbypossum_Spool_Envelope.Envelope_OK then
            return False;
         end if;

         Stabbypossum_Spool_Envelope.Decode
           (To_String (Encoded), Envelope, Envelope_Status);
         return Envelope_Status = Stabbypossum_Spool_Envelope.Envelope_OK
           and then Stabbypossum_Spool_Envelope.UID (Envelope) = ""
           and then Stabbypossum_Spool_Envelope.Scope (Envelope) =
             Stabbypossum_Spool_Envelope_Helpers.Global_Scope;
      exception
         when others =>
            return False;
      end Envelope_Tests;

      --  A job whose moment has not come yet: a poll waiting to close, a
      --  post waiting for its hour.  Everything else here publishes with
      --  a due date in the past, which lands in ready, so the waiting
      --  state went unexercised -- and while it did, an envelope check
      --  that refused every waiting job at once went unnoticed and no
      --  poll and no scheduled post could be created at all.
      function Deferred_Publication_Test return Boolean is
         Queue        : Stabbypossum_Durable_Spool.V2.Queue_Handle;
         Publish_Status : Stabbypossum_Durable_Spool.V2.Publication_Status;
         Published_ID : Unbounded_String;
         Data         : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Object;
         Logical_ID   : constant String :=
           String'(GNAT.SHA256.Digest ("deferred-publication-selftest"));
         Far_Future   : constant Stabbypossum_Spool_Helpers.V2_Timestamp :=
           Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds
           + 3_600 * 1_000_000;
      begin
         Data := Stabbypossum_JSON.With_Field
           (Data, "message",
            Stabbypossum_JSON.Create ("https://local.example/uriel/p/1"));

         declare
            Opened : Stabbypossum_Durable_Spool.V2.Open_Status;
            use type Stabbypossum_Durable_Spool.V2.Open_Status;
         begin
            Stabbypossum_Durable_Spool.V2.Open_Queue
              (Base, Stabbypossum_Spool_Envelope_Helpers.User_Scope, "uriel",
               Stabbypossum_Spool_V2_Runtime.Generation,
               Stabbypossum_Durable_Spool.V2.Current_Unix_Microseconds,
               Queue, Opened);
            if Opened /= Stabbypossum_Durable_Spool.V2.Queue_Ready then
               return False;
            end if;
         end;

         Stabbypossum_Durable_Spool.V2.Publish_Canonical
           (Queue,
            Stabbypossum_Spool_Envelope_Helpers.Close_Question_Job,
            "uriel",
            Data,
            Logical_ID,
            Far_Future,
            Queue_ID => Published_ID,
            Status   => Publish_Status);

         --  The whole point: a due date in the future must publish, not
         --  be refused for the retry count it is entitled to have.
         return Publish_Status = Stabbypossum_Durable_Spool.V2.Published;
      end Deferred_Publication_Test;


      --  Regression coverage for the Overwrite=False durable-write rename
      --  leak in Stabbypossum_FS: if the final same-directory rename of the
      --  "<file>.<writer>.tmp" staging file onto its destination fails,
      --  the orphaned staging file must never survive the call. Run without fault
      --  injection this only exercises the ordinary success path; run
      --  under tests/run_rename_fault_selftest.sh (which LD_PRELOADs an
      --  interposed rename() that fails exactly for these two Fault_Path
      --  values) it reproduces the bug and proves the fix.
      function Fault_Target_List_Contains
        (List : String; Fault_Path : String) return Boolean
      is
      begin
         for Start_At in List'Range loop
            declare
               Remaining : constant String := List (Start_At .. List'Last);
            begin
               if Remaining'Length >= Fault_Path'Length
                 and then Remaining
                   (Remaining'First
                    .. Remaining'First + Fault_Path'Length - 1)
                   = Fault_Path
                 and then (Remaining'Length = Fault_Path'Length
                            or else Remaining
                              (Remaining'First + Fault_Path'Length) = ':')
               then
                  return True;
               end if;
            end;
         end loop;
         return False;
      end Fault_Target_List_Contains;

      function Rename_Fault_Tmp_Cleanup_Test
        (Fault_Path : String;
         Storage_Domain : Boolean) return Boolean
      is
         --  Any staging file left beside the target, whatever writer
         --  prepared it.
         function Staging_Left return Boolean is
            Search : Ada.Directories.Search_Type;
            Item   : Ada.Directories.Directory_Entry_Type;
            Found  : Boolean := False;
         begin
            Ada.Directories.Start_Search
              (Search, Ada.Directories.Containing_Directory (Fault_Path),
               "*.tmp");
            while Ada.Directories.More_Entries (Search) loop
               Ada.Directories.Get_Next_Entry (Search, Item);
               Found := True;
            end loop;
            Ada.Directories.End_Search (Search);
            return Found;
         end Staging_Left;
         Faulted : constant Boolean :=
           Ada.Environment_Variables.Exists
             ("STABBYPOSSUM_FAULT_RENAME_TARGET")
           and then Fault_Target_List_Contains
             (Ada.Environment_Variables.Value
                ("STABBYPOSSUM_FAULT_RENAME_TARGET"),
              Fault_Path);
         Wrote : Boolean;
      begin
         if Stabbypossum_FS.Exists
           (Ada.Directories.Containing_Directory (Fault_Path))
         then
            Stabbypossum_FS.Delete_Tree
              (Ada.Directories.Containing_Directory (Fault_Path));
         end if;
         Stabbypossum_FS.Create_Path
           (Ada.Directories.Containing_Directory (Fault_Path));

         if Storage_Domain then
            Wrote :=
              Stabbypossum_FS.Write_Durable_Exact_Storage_File_Under
                (Base, Fault_Path, "{""guarded"":true}",
                 Overwrite => False);
         else
            Wrote :=
              Stabbypossum_FS.Write_Durable_Exact_Text_File_Under
                (Base, Fault_Path, "{""guarded"":true}",
                 Overwrite => False);
         end if;

         return not Staging_Left
           and then Stabbypossum_FS.Exists (Fault_Path) = Wrote
           and then (if Faulted then not Wrote else Wrote);
      exception
         when others =>
            return False;
      end Rename_Fault_Tmp_Cleanup_Test;
   begin
      return Envelope_Tests
        and then Rename_Fault_Tmp_Cleanup_Test
          (Rename_Fault_Spool_Path, Storage_Domain => False)
        and then Rename_Fault_Tmp_Cleanup_Test
          (Rename_Fault_Storage_Path, Storage_Domain => True)
        and then Deferred_Publication_Test
        and then Stabbypossum_Spool_IO.V2.Run_Phase_Two_Selftest (Base);
   exception
      when others =>
         return False;
   end Run;
end Stabbypossum_Spool_Selftest;
