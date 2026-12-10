with Stabbypossum_Local_Delivery_Helpers;
with Stabbypossum_Purge_Helpers;
with Stabbypossum_Spool_Helpers;

package body Stabbypossum_Local_Delivery_Purge is
   use type Ada.Calendar.Time;
   use type Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
   use type Stabbypossum_Local_Delivery.Journal_Recovery_Status;
   use type Stabbypossum_Local_Delivery.Mutation_Operation;

   procedure Probe_Object
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID : String;
      Status    : out Reference_Status)
   is
      Entry_Key : Ada.Strings.Unbounded.Unbounded_String;
      Last_Mutation_Key : Ada.Strings.Unbounded.Unbounded_String;
      Last_Operation : Stabbypossum_Local_Delivery.Mutation_Operation;
      Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
      Record_Count : Natural := 0;
      Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;

      procedure Lookup_Object is
      begin
         Stabbypossum_Local_Delivery.Find_Entry_State
           (Target            => Target,
            Entry_ID          => "",
            Object_ID         => Object_ID,
            Entry_Key         => Entry_Key,
            Last_Mutation_Key => Last_Mutation_Key,
            Last_Operation    => Last_Operation,
            Status            => Lookup);
      end Lookup_Object;
   begin
      if Object_ID = "" or else not Stabbypossum_Local_Delivery.Is_Valid (Target) then
         Status := Reference_Indeterminate;
         return;
      end if;

      Lookup_Object;
      if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
      then
         --  One-shot maintenance commands and newly-created empty user
         --  timelines may not yet have activated their durable point-state.
         --  Recover under the timeline gate; only a conclusive recovery may
         --  be retried as a membership probe.
         Stabbypossum_Local_Delivery.Recover_Journal
           (Target, Record_Count, Recovery);
         if Recovery not in
           Stabbypossum_Local_Delivery.Journal_Recovery_Ready
             | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
         then
            Status := Reference_Indeterminate;
            return;
         end if;
         Lookup_Object;
      end if;
      case Lookup is
         when Stabbypossum_Local_Delivery.Entry_Key_Found =>
            Status :=
              (if Last_Operation = Stabbypossum_Local_Delivery.Upsert_Operation
               then Reference_Found else Reference_Absent);
         when Stabbypossum_Local_Delivery.Entry_Key_Not_Found =>
            Status := Reference_Absent;
         when others =>
            Status := Reference_Indeterminate;
      end case;
   exception
      when others =>
         Status := Reference_Indeterminate;
   end Probe_Object;

   procedure Probe_Membership_Age
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID : String;
      Cutoff    : Ada.Calendar.Time;
      Status    : out Membership_Age_Status)
   is
      use Ada.Strings.Unbounded;
      Entry_Key : Unbounded_String;
      Last_Mutation_Key : Unbounded_String;
      Last_Operation : Stabbypossum_Local_Delivery.Mutation_Operation;
      Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
      Record_Count : Natural := 0;
      Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;

      procedure Lookup_State is
      begin
         Stabbypossum_Local_Delivery.Find_Entry_State
           (Target            => Target,
            Entry_ID          => "",
            Object_ID         => Object_ID,
            Entry_Key         => Entry_Key,
            Last_Mutation_Key => Last_Mutation_Key,
            Last_Operation    => Last_Operation,
            Status            => Lookup);
      end Lookup_State;
   begin
      if Object_ID = "" or else not Stabbypossum_Local_Delivery.Is_Valid (Target)
      then
         Status := Membership_Age_Indeterminate;
         return;
      end if;

      Lookup_State;
      if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
      then
         Stabbypossum_Local_Delivery.Recover_Journal
           (Target, Record_Count, Recovery);
         if Recovery not in
           Stabbypossum_Local_Delivery.Journal_Recovery_Ready
             | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
         then
            Status := Membership_Age_Indeterminate;
            return;
         end if;
         Lookup_State;
      end if;

      case Lookup is
         when Stabbypossum_Local_Delivery.Entry_Key_Found =>
            if Last_Operation = Stabbypossum_Local_Delivery.Delete_Operation then
               Status := Membership_Absent;
            else
               declare
                  Metadata : constant
                    Stabbypossum_Spool_Helpers.V2_Queue_ID_Metadata :=
                      Stabbypossum_Spool_Helpers.Parse_V2_Queue_ID
                        (To_String (Entry_Key));
                  Epoch : constant Ada.Calendar.Time :=
                    Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
               begin
                  if not Metadata.Valid then
                     Status := Membership_Age_Indeterminate;
                  else
                     declare
                        Seconds : constant
                          Stabbypossum_Spool_Helpers.V2_Timestamp :=
                            Metadata.Timestamp_Us / 1_000_000;
                        Micros : constant
                          Stabbypossum_Spool_Helpers.V2_Timestamp :=
                            Metadata.Timestamp_Us mod 1_000_000;
                        Entry_Time : constant Ada.Calendar.Time :=
                          Epoch + Duration (Seconds)
                          + Duration (Micros) / 1_000_000.0;
                     begin
                        Status :=
                          (if Entry_Time < Cutoff
                           then Membership_Expired else Membership_Fresh);
                     end;
                  end if;
               end;
            end if;
         when Stabbypossum_Local_Delivery.Entry_Key_Not_Found =>
            Status := Membership_Absent;
         when others =>
            Status := Membership_Age_Indeterminate;
      end case;
   exception
      when others =>
         Status := Membership_Age_Indeterminate;
   end Probe_Membership_Age;

   procedure Prepare_Delete
     (Target       : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID    : String;
      Entry_Key    : out Ada.Strings.Unbounded.Unbounded_String;
      Mutation_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Status       : out Delete_Preparation_Status;
      Entry_ID     : String := "")
   is
      use Ada.Strings.Unbounded;
      Last_Mutation_Key : Unbounded_String;
      Last_Operation : Stabbypossum_Local_Delivery.Mutation_Operation;
      Lookup : Stabbypossum_Local_Delivery.Entry_Key_Lookup_Status;
      Record_Count : Natural := 0;
      Recovery : Stabbypossum_Local_Delivery.Journal_Recovery_Status;

      procedure Lookup_State is
      begin
         Stabbypossum_Local_Delivery.Find_Entry_State
           (Target            => Target,
            Entry_ID          => Entry_ID,
            Object_ID         => Object_ID,
            Entry_Key         => Entry_Key,
            Last_Mutation_Key => Last_Mutation_Key,
            Last_Operation    => Last_Operation,
            Status            => Lookup);
      end Lookup_State;
   begin
      Entry_Key := Null_Unbounded_String;
      Mutation_Key := Null_Unbounded_String;
      Lookup_State;
      if Lookup = Stabbypossum_Local_Delivery.Entry_Key_Journal_Not_Recovered
      then
         --  A maintenance command can run in a fresh process without any
         --  prior local-timeline read.  Activate the durable point-state
         --  before deriving the strictly-later delete mutation.  Failure is
         --  never interpreted as a missing membership.
         Stabbypossum_Local_Delivery.Recover_Journal
           (Target, Record_Count, Recovery);
         if Recovery not in
           Stabbypossum_Local_Delivery.Journal_Recovery_Ready
             | Stabbypossum_Local_Delivery.Journal_Recovery_Empty
         then
            Status := Delete_Indeterminate;
            return;
         end if;
         Lookup_State;
      end if;
      case Lookup is
         when Stabbypossum_Local_Delivery.Entry_Key_Found =>
            if Last_Operation = Stabbypossum_Local_Delivery.Delete_Operation then
               Status := Delete_Not_Found;
            else
               declare
                  Previous : constant String := To_String (Last_Mutation_Key);
                  Candidate : constant String :=
                    Stabbypossum_Purge_Helpers.Successor_Order_Key (Previous);
               begin
                  --  The SPARK helper proves both validity and strict ordering.
                  --  Keep the integration boundary fail closed as well: a
                  --  candidate which is not accepted by the domain validator or
                  --  does not advance the durable mutation order can never
                  --  retire a membership.
                  if Candidate = ""
                    or else not
                      Stabbypossum_Local_Delivery_Helpers.Valid_Order_Key
                        (Candidate)
                    or else not
                      Stabbypossum_Local_Delivery_Helpers.Order_Key_Is_Later
                        (Candidate, Previous)
                  then
                     Status := Delete_Order_Exhausted;
                  else
                     Mutation_Key := To_Unbounded_String (Candidate);
                     Status := Delete_Ready;
                  end if;
               end;
            end if;
         when Stabbypossum_Local_Delivery.Entry_Key_Not_Found =>
            Status := Delete_Not_Found;
         when others =>
            Status := Delete_Indeterminate;
      end case;
   exception
      when others =>
         Entry_Key := Ada.Strings.Unbounded.Null_Unbounded_String;
         Mutation_Key := Ada.Strings.Unbounded.Null_Unbounded_String;
         Status := Delete_Indeterminate;
   end Prepare_Delete;
end Stabbypossum_Local_Delivery_Purge;
