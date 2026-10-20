with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Stabbypossum_JSON; use Stabbypossum_JSON;

with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_Log;
with Stabbypossum_Sanitization_Helpers;
with Stabbypossum_Spool_Envelope.V2;
with Stabbypossum_Spool_Envelope_Helpers;
use type Stabbypossum_Spool_Envelope_Helpers.Job_Kind;
with Stabbypossum_Spool_Helpers;

package body Stabbypossum_Spool_Sanitizer is
   use type Stabbypossum_JSON.Value_Kind;
   package Envelope renames Stabbypossum_Spool_Envelope.V2;
   package Policy renames Stabbypossum_Sanitization_Helpers;
   package IO renames Stabbypossum_Spool_IO.V2;

   use type Envelope.Envelope_Status;
   use type IO.Transition_Status;
   use type Policy.Last_Result;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
   use type Stabbypossum_Spool_Envelope_Helpers.Envelope_Source;
   use type Stabbypossum_Spool_Helpers.V2_Spool_State;

   function Failure_Result
     (Status : Envelope.Envelope_Status) return Policy.Last_Result is
   begin
      case Status is
         when Envelope.Control_Too_Large =>
            return Policy.Control_Too_Large;
         when Envelope.Invalid_UTF8 =>
            return Policy.Invalid_UTF8;
         when Envelope.Invalid_JSON | Envelope.Invalid_Root =>
            return Policy.Invalid_JSON;
         when Envelope.Duplicate_JSON_Key =>
            return Policy.Duplicate_JSON_Key;
         when Envelope.JSON_Depth_Exceeded =>
            return Policy.JSON_Depth_Exceeded;
         when Envelope.JSON_Node_Exceeded =>
            return Policy.JSON_Node_Exceeded;
         when Envelope.JSON_Member_Exceeded =>
            return Policy.JSON_Member_Exceeded;
         when Envelope.JSON_Array_Exceeded =>
            return Policy.JSON_Array_Exceeded;
         when Envelope.JSON_Name_Exceeded =>
            return Policy.JSON_Name_Exceeded;
         when Envelope.JSON_String_Exceeded =>
            return Policy.JSON_String_Exceeded;
         when Envelope.Invalid_Source =>
            return Policy.Invalid_Source;
         when Envelope.Invalid_Auth_Context =>
            return Policy.Invalid_Auth_Context;
         when Envelope.Invalid_Scope =>
            return Policy.Scope_Kind_Mismatch;
         when Envelope.Missing_Required_Field =>
            return Policy.Missing_Required_Field;
         when Envelope.Wrong_Field_Type =>
            return Policy.Wrong_Field_Type;
         when Envelope.Forbidden_Field | Envelope.Invalid_Field_Set =>
            return Policy.Forbidden_Field;
         when Envelope.Invalid_URI =>
            return Policy.Invalid_URI;
         when Envelope.Invalid_Host =>
            return Policy.Invalid_Host;
         when Envelope.Invalid_Activity =>
            return Policy.Invalid_Activity;
         when Envelope.Invalid_Base64 =>
            return Policy.Invalid_Base64;
         when Envelope.Raw_Hash_Mismatch =>
            return Policy.Raw_Hash_Mismatch;
         when Envelope.Invalid_State_Envelope =>
            return Policy.Invalid_State_Envelope;
         when Envelope.Invalid_Queue_ID =>
            return Policy.Invalid_Control_Name;
         when Envelope.Envelope_OK =>
            return Policy.Result_None;
         when others =>
            return Policy.Invalid_Envelope;
      end case;
   end Failure_Result;

   function Canonical_Source
     (Source : Stabbypossum_Spool_Envelope_Helpers.Envelope_Source)
      return Stabbypossum_Spool_Envelope_Helpers.Envelope_Source is
   begin
      if Source =
        Stabbypossum_Spool_Envelope_Helpers.Legacy_Verified_Input_Source
      then
         return Stabbypossum_Spool_Envelope_Helpers.Legacy_Import_Source;
      end if;
      return Source;
   end Canonical_Source;

   function Result_Name (Result : Sanitizer_Result) return String is
   begin
      case Result is
         when No_Sanitization_Job  => return "no-job";
         when Canonical_Ready      => return "canonical-ready";
         when Canonical_Scheduled  => return "canonical-scheduled";
         when Invalid_Quarantined  => return "invalid-quarantined";
         when Poison_Quarantined   => return "poison-quarantined";
         when Sanitizer_IO_Failure => return "io-failure";
      end case;
   end Result_Name;

   function Activity_Collections_Result
     (Message : Stabbypossum_JSON.Value) return Policy.Last_Result
   is
      type Collection_Kind is
        (Audience_Collection, Tag_Collection, Attachment_Collection);

      Audience_Count   : Natural := 0;
      Tag_Count        : Natural := 0;
      Attachment_Count : Natural := 0;
      Limit_Exceeded   : Boolean := False;
      Invalid_Shape    : Boolean := False;

      procedure Walk (Value : Stabbypossum_JSON.Value);

      procedure Add_One
        (Count : in out Natural;
         Limit : Policy.Sanitization_Limit)
      is
      begin
         if not Policy.Within_Limit (Count, Limit) then
            Limit_Exceeded := True;
         elsif Count = Policy.Limit_Value (Limit) then
            --  The counter is deliberately saturated one past its bound.
            --  Limit_Value is a small Positive schema constant, so the
            --  guarded increment cannot overflow Natural.
            Count := Count + 1;
            Limit_Exceeded := True;
         else
            Count := Count + 1;
         end if;
      end Add_One;

      procedure Count_Entry
        (Value : Stabbypossum_JSON.Value;
         Kind  : Collection_Kind)
      is
         procedure Increment is
         begin
            case Kind is
               when Audience_Collection =>
                  Add_One (Audience_Count, Policy.Audience_Entry_Limit);
               when Tag_Collection =>
                  Add_One (Tag_Count, Policy.Tag_Entry_Limit);
               when Attachment_Collection =>
                  Add_One
                    (Attachment_Count, Policy.Attachment_Entry_Limit);
            end case;
         end Increment;
      begin
         case Stabbypossum_JSON.Kind (Value) is
            when Stabbypossum_JSON.Null_Value =>
               null;
            when Stabbypossum_JSON.String_Value =>
               Increment;
            when Stabbypossum_JSON.Object_Value =>
               Increment;
               Walk (Value);
            when Stabbypossum_JSON.Array_Value =>
               declare
                  Items : constant Stabbypossum_JSON.Value := Value;
               begin
                  for Index in 1 .. Length (Items) loop
                     Count_Entry (Element (Items, Index), Kind);
                  end loop;
               end;
            when others =>
               Invalid_Shape := True;
         end case;
      end Count_Entry;

      procedure Walk (Value : Stabbypossum_JSON.Value) is
         procedure Visit_Field
           (Name  : String;
            Child : Stabbypossum_JSON.Value)
         is
         begin
            if Name = "to"
              or else Name = "cc"
              or else Name = "bto"
              or else Name = "bcc"
              or else Name = "audience"
            then
               Count_Entry (Child, Audience_Collection);
            elsif Name = "tag" then
               Count_Entry (Child, Tag_Collection);
            elsif Name = "attachment" then
               Count_Entry (Child, Attachment_Collection);
            else
               Walk (Child);
            end if;
         end Visit_Field;
      begin
         case Stabbypossum_JSON.Kind (Value) is
            when Stabbypossum_JSON.Object_Value =>
               Stabbypossum_JSON.Iterate (Value, Visit_Field'Access);
            when Stabbypossum_JSON.Array_Value =>
               declare
                  Items : constant Stabbypossum_JSON.Value := Value;
               begin
                  for Index in 1 .. Length (Items) loop
                     Walk (Element (Items, Index));
                  end loop;
               end;
            when others =>
               null;
         end case;
      end Walk;
   begin
      Walk (Message);
      if Limit_Exceeded then
         return Policy.JSON_Array_Exceeded;
      elsif Invalid_Shape then
         return Policy.Invalid_Activity;
      else
         return Policy.Result_None;
      end if;
   end Activity_Collections_Result;

   procedure Sanitize
     (Partition : in out IO.Partition_Handle;
      Job       : in out IO.Physical_Job;
      Now_Us    : IO.V2_Timestamp;
      Result    : out Sanitizer_Result)
   is
      Acquired : Envelope.Decoded_Envelope;
      Decode_Status : Envelope.Envelope_Status;
      Attempt : Policy.Sanitization_Attempt := (Valid => False, Value => 0);
      Encoded : Unbounded_String;
      Replace_Status : IO.Transition_Status;
      Move_Status : IO.Transition_Status;

      procedure Log_Result
        (Outcome : Sanitizer_Result;
         Reason  : Policy.Last_Result;
         Target  : Stabbypossum_Spool_Helpers.V2_Spool_State)
      is
         Valid_Envelope : constant Boolean := Envelope.Is_Valid (Acquired);
      begin
         Stabbypossum_Log.Debug_XULF
           (Context => "spool-v2.sanitizer",
            Event   => "sanitize-result",
            Reason  => Policy.Last_Result_Name (Reason),
            File    => "src/storage/stabbypossum_spool_sanitizer.adb",
            Line    => 128,
            Site    => "xulf-3b8e1293-e3c3-4ffc-9b50-cfb65d27d153",
            Extra   =>
              Stabbypossum_Log.Field ("action", "sanitize")
              & Stabbypossum_Log.Field
                ("partition", IO.Partition_Name (Partition))
              & Stabbypossum_Log.Field ("queue-id", IO.Queue_ID (Job))
              & Stabbypossum_Log.Field
                ("logical-id",
                 (if Valid_Envelope then Envelope.Logical_ID (Acquired)
                  else "n/a"))
              & Stabbypossum_Log.Field ("kind", "input")
              & Stabbypossum_Log.Field
                ("source",
                 (if Valid_Envelope then
                    Stabbypossum_Spool_Envelope_Helpers.Source_Name
                      (Envelope.Source (Acquired))
                  else "n/a"))
              & Stabbypossum_Log.Field ("from-state", "sanitizing")
              & Stabbypossum_Log.Field
                ("to-state",
                 Stabbypossum_Spool_Helpers.V2_State_Directory_Name (Target))
              & Stabbypossum_Log.Field
                ("generation", IO.Generation (Partition))
              & Stabbypossum_Log.Field
                ("attempt-count",
                 Integer'(if Attempt.Valid then Attempt.Value else 0))
              & Stabbypossum_Log.Field ("retry-count", 0)
              & Stabbypossum_Log.Field
                ("byte-count", Integer (IO.Payload (Job)'Length))
              & Stabbypossum_Log.Field ("result", Result_Name (Outcome))
              & Stabbypossum_Log.Field ("retry", "false"),
            Required_Fields =>
              "action,partition,queue-id,logical-id,kind,source,"
              & "from-state,to-state,generation,attempt-count,retry-count,"
              & "byte-count,result,retry");
      end Log_Result;

      --  ingress has one exit.  It cleans, and hands everything to
      --  validation: cleaned or not, due now or later, going out or
      --  coming in -- none of that is its decision.  It used to choose
      --  between five targets, which is how a payload could reach a
      --  door without ever being judged.
      function Sanitized_Reason
        return Stabbypossum_Spool_Helpers.V2_Transition_Reason
      is (Stabbypossum_Spool_Helpers.V2_Sanitize_Validation);

      --  Derived, not chosen again: the table says where a reason
      --  leads, and a second copy of that here is a second thing to
      --  keep in step.
      function Sanitized_Target
        return Stabbypossum_Spool_Helpers.V2_Spool_State
      is (Stabbypossum_Spool_Helpers.V2_Next_State (Sanitized_Reason));

      procedure Move_To_Quarantine
        (Reason : Policy.Last_Result;
         Poison : Boolean)
      is
         Rewritten : Unbounded_String;
         Encode_Status : Envelope.Envelope_Status;
         Rewrite_Ready : Boolean := False;
      begin
         --  The quarantined control carries the attempt count and the
         --  reason; it is written together with the move.
         if Envelope.Is_Valid (Acquired)
           and then Envelope.Form (Acquired) =
             Stabbypossum_Spool_Envelope_Helpers.Acquired_Form
           and then Attempt.Valid
         then
            Envelope.Encode_Acquired
              (State                 => Stabbypossum_Spool_Helpers.V2_Validation,
               Queue_ID              => Envelope.Queue_ID (Acquired),
               Logical_ID            => Envelope.Logical_ID (Acquired),
               Scope                 => Envelope.Scope (Acquired),
               UID                   => Envelope.UID (Acquired),
               Source                => Envelope.Source (Acquired),
               Verified_Key_ID       => Envelope.Verified_Key_ID (Acquired),
               Created_Us            => Envelope.Created_Us (Acquired),
               Due_Us                => Envelope.Due_Us (Acquired),
               Sanitization_Attempts => Attempt.Value,
               Last_Result           => Reason,
               Content_Type          => Envelope.Content_Type (Acquired),
               Raw_Body              => Envelope.Raw_Body (Acquired),
               Request               => Envelope.Request (Acquired),
               Payload               => Rewritten,
               Status                => Encode_Status);
            Rewrite_Ready := Encode_Status = Envelope.Envelope_OK;
         end if;

         --  ingress cleans and does not judge: it has one exit,
         --  validation.  A payload it could not clean goes there still
         --  raw, with the attempt and the reason written in it, and
         --  validation stops it -- that is the state whose job it is.
         --  It was left in ingress instead, reported quarantined, and
         --  taken again at every pass ahead of every newer payload.
         if Rewrite_Ready then
            IO.Move_Claimed_With_Payload
              (Partition, Job, To_String (Rewritten),
               Stabbypossum_Spool_Helpers.V2_Validation,
               Stabbypossum_Spool_Helpers.V2_Sanitize_Validation,
               Envelope.Due_Us (Acquired), Move_Status);
         else
            IO.Move_Claimed
              (Partition, Job,
               Stabbypossum_Spool_Helpers.V2_Validation,
               Stabbypossum_Spool_Helpers.V2_Sanitize_Validation,
               IO.Due_Us (Job), Move_Status);
         end if;
         if Move_Status = IO.Transition_Succeeded then
            Result :=
              (if Poison then Poison_Quarantined else Invalid_Quarantined);
         else
            Result := Sanitizer_IO_Failure;
         end if;
         Log_Result
           (Result, Reason,
            (if Move_Status = IO.Transition_Succeeded then
                Stabbypossum_Spool_Helpers.V2_Validation
             else Stabbypossum_Spool_Helpers.V2_Ingress));
      end Move_To_Quarantine;
   begin
      Result := Sanitizer_IO_Failure;
      if not IO.Is_Claimed (Job)
        or else IO.State (Job) /= Stabbypossum_Spool_Helpers.V2_Ingress
      then
         Log_Result
           (Result, Policy.Invalid_State_Envelope,
            Stabbypossum_Spool_Helpers.V2_Ingress);
         return;
      end if;

      --  Already sanitized: the canonical content replaced the raw one in
      --  place and the process stopped before the rename.  Only the rename
      --  is left to do.
      declare
         Done : Envelope.Decoded_Envelope;
         Done_Status : Envelope.Envelope_Status;
         Move_Status : IO.Transition_Status;
      begin
         Envelope.Decode
           (IO.Payload (Job), Sanitized_Target, IO.Queue_ID (Job), Done,
            Done_Status);
         if Done_Status = Envelope.Envelope_OK
           and then Envelope.Form (Done) =
             Stabbypossum_Spool_Envelope_Helpers.Canonical_Form
         then
            IO.Move_Claimed
              (Partition, Job, Sanitized_Target, Sanitized_Reason,
               Envelope.Due_Us (Done), Move_Status);
            Result :=
              (if Move_Status = IO.Transition_Succeeded
               then Canonical_Ready else Sanitizer_IO_Failure);
            return;
         end if;
      end;

      Envelope.Decode
        (IO.Payload (Job), Stabbypossum_Spool_Helpers.V2_Ingress,
         IO.Queue_ID (Job), Acquired, Decode_Status);
      if Decode_Status /= Envelope.Envelope_OK
        or else not Envelope.Is_Valid (Acquired)
        or else Envelope.Form (Acquired) /=
          Stabbypossum_Spool_Envelope_Helpers.Acquired_Form
      then
         Attempt := (Valid => False, Value => 0);
         Move_To_Quarantine (Failure_Result (Decode_Status), False);
         return;
      end if;

      Attempt := Policy.Next_Sanitization_Attempt
        (Envelope.Sanitization_Attempts (Acquired));
      if not Attempt.Valid then
         Move_To_Quarantine
           (Policy.Sanitization_Attempts_Exhausted, True);
         return;
      end if;

      --  Commit the started attempt before parsing.  A crash after this point
      --  is observable and bounded by recovery's poison-attempt rule.
      Envelope.Encode_Acquired
        (State                 => Stabbypossum_Spool_Helpers.V2_Ingress,
         Queue_ID              => Envelope.Queue_ID (Acquired),
         Logical_ID            => Envelope.Logical_ID (Acquired),
         Scope                 => Envelope.Scope (Acquired),
         UID                   => Envelope.UID (Acquired),
         Source                => Envelope.Source (Acquired),
         Verified_Key_ID       => Envelope.Verified_Key_ID (Acquired),
         Created_Us            => Envelope.Created_Us (Acquired),
         Due_Us                => Envelope.Due_Us (Acquired),
         Sanitization_Attempts => Attempt.Value,
         Last_Result           => Policy.Result_None,
         Content_Type          => Envelope.Content_Type (Acquired),
         Raw_Body              => Envelope.Raw_Body (Acquired),
         Request               => Envelope.Request (Acquired),
         Payload               => Encoded,
         Status                => Decode_Status);
      if Decode_Status /= Envelope.Envelope_OK then
         Move_To_Quarantine (Failure_Result (Decode_Status), False);
         return;
      end if;
      IO.Replace_Claimed
        (Partition, Job, To_String (Encoded), Replace_Status);
      if Replace_Status /= IO.Transition_Succeeded then
         Result := Sanitizer_IO_Failure;
         Log_Result
           (Result, Policy.Invalid_Envelope,
            Stabbypossum_Spool_Helpers.V2_Ingress);
         return;
      end if;

      declare
         Message : Stabbypossum_JSON.Value := Stabbypossum_JSON.Create_Null;
         Data : Stabbypossum_JSON.Value := Create_Object;
      begin
         begin
            Message := Read
              (Envelope.Raw_Body (Acquired));
         exception
            when Stabbypossum_JSON.Invalid_JSON =>
               Move_To_Quarantine (Policy.Invalid_JSON, False);
               return;
            when others =>
               Result := Sanitizer_IO_Failure;
               Log_Result
                 (Result, Policy.Invalid_JSON,
                  Stabbypossum_Spool_Helpers.V2_Ingress);
               return;
         end;
         if Stabbypossum_JSON.Kind (Message) /= Stabbypossum_JSON.Object_Value then
            Move_To_Quarantine (Policy.Invalid_Activity, False);
            return;
         end if;

         --  The current worker model consumes Activity objects with a scalar
         --  type and actor URI.  Reject a shape that would otherwise become a
         --  durable canonical job only to fail after HTTP already returned
         --  success.  Unknown Activity types remain extensible and are dealt
         --  with by the closed business policy later.
         if not Stabbypossum_JSON.Has_Field (Message, "type")
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Message, "type"))
             /= Stabbypossum_JSON.String_Value
           or else not Stabbypossum_JSON.Has_Field (Message, "actor")
           or else Stabbypossum_JSON.Kind (Stabbypossum_JSON.Field (Message, "actor")) /=
             Stabbypossum_JSON.String_Value
         then
            Move_To_Quarantine (Policy.Invalid_Activity, False);
            return;
         end if;
         declare
            Activity_Type : constant String := String_Field (Message, "type");
            Actor_URI     : constant String := String_Field (Message, "actor");
         begin
            if Activity_Type = ""
              or else not Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL
                (Actor_URI)
            then
               Move_To_Quarantine (Policy.Invalid_Activity, False);
               return;
            end if;
         end;

         declare
            Collection_Result : constant Policy.Last_Result :=
              Activity_Collections_Result (Message);
         begin
            if Collection_Result /= Policy.Result_None then
               Move_To_Quarantine (Collection_Result, False);
               return;
            end if;
         end;

         Data := With_Field (Data, "message", Message);
         Data := With_Field (Data, "req", Envelope.Request (Acquired));
         Envelope.Encode_Canonical
           (State                 => Sanitized_Target,
            Queue_ID              => Envelope.Queue_ID (Acquired),
            Logical_ID            => Envelope.Logical_ID (Acquired),
            Scope                 => Envelope.Scope (Acquired),
            Kind                  =>
              Stabbypossum_Spool_Envelope_Helpers.Input_Job,
            UID                   => Envelope.UID (Acquired),
            Source                => Canonical_Source
              (Envelope.Source (Acquired)),
            Verified_Key_ID       => Envelope.Verified_Key_ID (Acquired),
            Created_Us            => Envelope.Created_Us (Acquired),
            Due_Us                => Envelope.Due_Us (Acquired),
            Retry_Count           => 0,
            Sanitization_Attempts => Attempt.Value,
            Last_Result           => Policy.Result_None,
            Data                  => Data,
            Payload               => Encoded,
            Status                => Decode_Status);
      end;

      if Decode_Status /= Envelope.Envelope_OK then
         Move_To_Quarantine (Failure_Result (Decode_Status), False);
         return;
      end if;
      --  The canonical control replaces the raw one in the same step as
      --  the move: the raw control stays in sanitization until the
      --  sanitized one is in place.
      IO.Move_Claimed_With_Payload
        (Partition, Job, To_String (Encoded),
         Sanitized_Target, Sanitized_Reason,
         Envelope.Due_Us (Acquired), Move_Status);
      if Move_Status /= IO.Transition_Succeeded then
         Result := Sanitizer_IO_Failure;
      elsif Envelope.Due_Us (Acquired) <= Now_Us then
         Result := Canonical_Ready;
      else
         Result := Canonical_Scheduled;
      end if;
      Log_Result
        (Result,
         (if Move_Status = IO.Transition_Succeeded then Policy.Result_None
          else Policy.Invalid_Envelope),
         (if Move_Status = IO.Transition_Succeeded then Sanitized_Target
          else Stabbypossum_Spool_Helpers.V2_Ingress));
   exception
      when others =>
         Result := Sanitizer_IO_Failure;
         Log_Result
           (Result, Policy.Invalid_Envelope,
            Stabbypossum_Spool_Helpers.V2_Ingress);
   end Sanitize;
end Stabbypossum_Spool_Sanitizer;
