with Dasyure_JSON_Lexical_Helpers;
with Dasyure_Instance_Policy_Helpers;
with Dasyure_Delete_Evidence_Helpers;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_Local_Delivery_Emission_Helpers;
with Dasyure_Requested_Content_Helpers;
with Dasyure_Queue_Worker_Helpers;
with Dasyure_FS_Helpers;
with Dasyure_Sanitization_Helpers;
with Dasyure_Spool_Envelope_Helpers;
with Dasyure_Spool_Helpers;
with Dasyure_Tarpit_Policy;

procedure Dasyure_Spool_V2_Policy_Selftest
  with SPARK_Mode => Off
is
   pragma Assertion_Policy (Check);
   package J renames Dasyure_JSON_Lexical_Helpers;
   package DE renames Dasyure_Delete_Evidence_Helpers;
   package L renames Dasyure_Local_Delivery_Helpers;
   package LE renames Dasyure_Local_Delivery_Emission_Helpers;
   package RC renames Dasyure_Requested_Content_Helpers;
   package W renames Dasyure_Queue_Worker_Helpers;
   package F renames Dasyure_FS_Helpers;
   package S renames Dasyure_Sanitization_Helpers;
   package E renames Dasyure_Spool_Envelope_Helpers;
   package Q renames Dasyure_Spool_Helpers;
   package T renames Dasyure_Tarpit_Policy;

   use type Q.V2_Lane;
   use type J.Counter_Result;
   use type J.Duplicate_Key_Decision;
   use type DE.Upsert_Action;
   use type L.Journal_File_Kind;
   use type LE.Authored_Mutation_Action;
   use type LE.Boost_Mutation_Action;
   use type LE.Boost_Mutation_Action;
   use type LE.Pending_Status_Update_Action;
   use type RC.Delivery_Action;
   use type W.Scheduled_Content_Action;
   use type E.Envelope_Form;
   use type E.Envelope_Source;
   use type Q.V2_Logical_Domain;
   use type Q.V2_Logical_Decision;
   use type Q.V2_Partition_Kind;
   use type Q.V2_Queue_ID_Metadata;
   use type Q.V2_Reservation;
   use type Q.V2_Spool_State;
   use type S.Admission_Status;
   use type S.Last_Result;
   use type S.Sanitization_Attempt;

   Zero_Hash : constant String (1 .. 64) := (others => '0');
   UTF8_UID  : constant String :=
     "u" & Character'Val (16#C3#) & Character'Val (16#B6#);
   Max_UID   : constant String (1 .. 128) := (others => 'a');
   Long_UID  : constant String (1 .. 129) := (others => 'a');
begin
   for Has_Choice in Boolean loop
      for Parent_Is_Question in Boolean loop
         pragma Assert
           (Dasyure_Instance_Policy_Helpers.Is_Poll_Vote_Shape
              ("Create", "Note", Has_Choice, Parent_Is_Question) =
            (Has_Choice and Parent_Is_Question));
         pragma Assert
           (Dasyure_Instance_Policy_Helpers.Is_Poll_Vote_Shape
              ("Create", "Article", Has_Choice, Parent_Is_Question) =
            (Has_Choice and Parent_Is_Question));
         pragma Assert
           (not Dasyure_Instance_Policy_Helpers.Is_Poll_Vote_Shape
              ("Update", "Note", Has_Choice, Parent_Is_Question));
         pragma Assert
           (not Dasyure_Instance_Policy_Helpers.Is_Poll_Vote_Shape
              ("Create", "Question", Has_Choice, Parent_Is_Question));
      end loop;
   end loop;
   pragma Assert
     (L.Select_Reservation_Key
        (Q.V2_Queue_ID (20, 0), "", Has_Frontier => False) =
        Q.V2_Queue_ID (20, 0));
   pragma Assert
     (L.Select_Reservation_Key
        (Q.V2_Queue_ID (20, 0), Q.V2_Queue_ID (10, 0),
         Has_Frontier => True) = Q.V2_Queue_ID (20, 0));
   pragma Assert
     (L.Select_Reservation_Key
        (Q.V2_Queue_ID (10, 0), Q.V2_Queue_ID (10, 0),
         Has_Frontier => True) = Q.V2_Queue_ID (10, 1));
   pragma Assert
     (L.Select_Reservation_Key
        (Q.V2_Queue_ID (10, 0), Q.V2_Queue_ID (20, 0),
         Has_Frontier => True) = Q.V2_Queue_ID (20, 1));

   --  Embedded group Create/Announce uses this same canonical-evidence gate:
   --  a durable Tombstone is terminal, while a live replay must use the
   --  existing canonical object rather than the embedded payload.
   pragma Assert
     (DE.Decide_Upsert (DE.Evidence_Deleted, Is_Create => True) =
        DE.Reject_Upsert);
   pragma Assert
     (DE.Decide_Upsert (DE.Evidence_Lookup_Error, Is_Create => True) =
        DE.Retry_Upsert);
   pragma Assert
     (DE.Decide_Upsert (DE.Evidence_Absent, Is_Create => True) =
        DE.Allow_Upsert);
   pragma Assert
     (DE.Decide_Upsert (DE.Evidence_Live, Is_Create => True) =
        DE.Allow_Upsert);
   pragma Assert
     (DE.Use_Existing_Canonical (DE.Evidence_Live, False));
   pragma Assert
     (not DE.Use_Existing_Canonical (DE.Evidence_Live, True));
   pragma Assert
     (not DE.Use_Existing_Canonical (DE.Evidence_Absent, False));
   pragma Assert
     (not DE.Use_Existing_Canonical (DE.Evidence_Deleted, False));

   for Evidence in DE.Evidence_State loop
      for Local_Owner in Boolean loop
         pragma Assert
           (DE.Preserve_Local_Canonical (Evidence, Local_Owner) =
              (DE."=" (Evidence, DE.Evidence_Live) and Local_Owner));
      end loop;
   end loop;

   pragma Assert
     (RC.Decide (False, False, False) = RC.Refresh_Only);
   pragma Assert
     (RC.Decide (False, True, True) = RC.Refresh_Only);
   pragma Assert
     (RC.Decide (True, False, True) = RC.Reject_Content);
   pragma Assert
     (RC.Decide (True, True, False) = RC.Retry_Projection);
   pragma Assert
     (RC.Decide (True, True, True) = RC.Publish_Home);

   pragma Assert
     (LE.Decide_Pending_Status_Update
        (False, False, False, False, False, False, False, False, False) =
        LE.Ordinary_Message);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, True, True, True, True, True) =
        LE.Apply_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, False, True, True, True, True, True, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, False, True, True, True, True, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, False, True, True, True, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, False, True, True, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, True, False, True, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, True, True, False, True, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, True, True, True, False, True) =
        LE.Reject_Pending_Status_Update);
   pragma Assert
     (LE.Decide_Pending_Status_Update
        (True, True, True, True, True, True, True, True, False) =
        LE.Reject_Pending_Status_Update);

   pragma Assert
     (LE.Decide_Authored
        (True, False, True, True, True, True) = LE.Upsert_Authored);
   pragma Assert
     (LE.Decide_Authored
        (True, False, True, True, False, True) = LE.Skip_Authored);
   pragma Assert
     (LE.Decide_Authored
        (False, True, False, True, False, True) = LE.Delete_Authored);
   pragma Assert
     (LE.Decide_Authored
        (False, True, False, False, False, True) = LE.Skip_Authored);
   pragma Assert (LE.Local_Shared_Inbox_Required (False, False));
   pragma Assert (not LE.Local_Shared_Inbox_Required (True, False));
   pragma Assert (not LE.Local_Shared_Inbox_Required (False, True));
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, True, True, True,
         DE.Evidence_Live, True) = LE.Upsert_Boost);
   pragma Assert
     (LE.Decide_Boost
        (False, True, True, True, True, True, True,
         DE.Evidence_Deleted, False) = LE.Delete_Boost);
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, False, True, True,
         DE.Evidence_Live, True) = LE.Skip_Boost);
   pragma Assert
     (LE.Decide_Boost
        (False, True, False, True, True, True, True,
         DE.Evidence_Live, True) = LE.Skip_Boost);
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, True, True, True,
         DE.Evidence_Deleted, True) = LE.Skip_Boost);
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, True, True, True,
         DE.Evidence_Lookup_Error, True) = LE.Retry_Boost);
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, True, True, True,
         DE.Evidence_Absent, False) = LE.Retry_Boost);
   pragma Assert
     (LE.Decide_Boost
        (True, False, False, True, True, True, True,
         DE.Evidence_Live, False) = LE.Skip_Boost);
   pragma Assert
     (LE.Should_Publish_Federated_Status (True, False));
   pragma Assert
     (not LE.Should_Publish_Federated_Status (True, True));
   pragma Assert
     (not LE.Should_Publish_Federated_Status (False, False));

   pragma Assert (L.Timeline_Name (L.Authored_Timeline) = "authored");
   pragma Assert (L.Valid_Owner (L.Authored_Timeline, "alice"));
   pragma Assert
     (L.Timeline_Allows_Projection
        (L.Authored_Timeline, L.Status_Projection));
   pragma Assert
     (not L.Timeline_Allows_Projection
        (L.Authored_Timeline, L.Notification_Projection));
   pragma Assert
     (L.Classify_Journal_File
        ("mutation-1788361234567890-02F-" & Zero_Hash & ".json") =
        L.Journal_Record);
   pragma Assert
     (L.Classify_Journal_File
        ("mutation-1788361234567890-02F-" & Zero_Hash & ".json.tmp") =
        L.Journal_Temporary);
   pragma Assert
     (L.Classify_Journal_File
        ("mutation-1788361234567890-02f-" & Zero_Hash & ".json") =
        L.Journal_Unknown);
   pragma Assert
     (L.Classify_Journal_File
        ("../mutation-1788361234567890-02F-" & Zero_Hash & ".json") =
        L.Journal_Unknown);

   --  Queue identifiers are chronological, fixed width and never wrap.
   declare
      Timestamps : constant array (Positive range <>) of Q.V2_Timestamp :=
        (0, 1, 9, 10, 99, 100, 1_788_361_234_567_890,
         Q.V2_Timestamp_Max);
   begin
      for Timestamp of Timestamps loop
         for Sequence in Q.V2_Sequence loop
            declare
               Encoded : constant String := Q.V2_Queue_ID (Timestamp, Sequence);
               Rebased : constant String (7 .. 26) := Encoded;
               Expected : constant Q.V2_Queue_ID_Metadata :=
                 (Valid => True, Timestamp_Us => Timestamp,
                  Sequence => Sequence);
            begin
               pragma Assert (Q.Parse_V2_Queue_ID (Encoded) = Expected);
               pragma Assert (Q.Parse_V2_Queue_ID (Rebased) = Expected);
            end;
         end loop;
      end loop;
   end;
   pragma Assert (Q.Valid_V2_Queue_ID ("1788361234567890-02F"));
   pragma Assert (not Q.Valid_V2_Queue_ID ("1788361234567890-02f"));
   pragma Assert (not Q.Valid_V2_Queue_ID ("178836123456789-02F"));
   pragma Assert (not Q.Valid_V2_Queue_ID ("1788361234567890_02F"));
   pragma Assert
     (Q.Parse_V2_Queue_ID ("1788361234567890-02F") =
        (Valid => True, Timestamp_Us => 1_788_361_234_567_890,
         Sequence => 16#02F#));
   pragma Assert (Q.V2_Queue_ID (1_788_361_234_567_890, 16#00F#) =
                    "1788361234567890-00F");
   pragma Assert (Q.V2_Queue_ID (1_788_361_234_567_890, 16#010#) =
                    "1788361234567890-010");
   pragma Assert
     (Q.V2_Queue_ID (1_788_361_234_567_890, 16#00F#) <
        Q.V2_Queue_ID (1_788_361_234_567_890, 16#010#));
   pragma Assert
     (Q.Reserve_V2_Queue_ID (101, 100, 99) =
        (Valid => True, Timestamp_Us => 101, Sequence => 0,
         Logical_Advance => False));
   pragma Assert
     (Q.Reserve_V2_Queue_ID (99, 100, 7) =
        (Valid => True, Timestamp_Us => 100, Sequence => 8,
         Logical_Advance => False));
   pragma Assert
     (Q.Reserve_V2_Queue_ID (100, 100, Q.V2_Sequence_Max) =
        (Valid => True, Timestamp_Us => 101, Sequence => 0,
         Logical_Advance => True));
   pragma Assert
     (not Q.Reserve_V2_Queue_ID
        (Q.V2_Timestamp_Max, Q.V2_Timestamp_Max, Q.V2_Sequence_Max).Valid);
   pragma Assert (Q.V2_Shard (0, 0) = '0');
   pragma Assert (Q.V2_Shard (15, 1) = '0');
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Tmp) = "tmp");
   pragma Assert
     (Q.V2_State_Directory_Name (Q.V2_Ingress) = "ingress");
   pragma Assert (not Q.V2_State_Uses_Generation (Q.V2_Ingress));
   pragma Assert (not Q.V2_State_Uses_Generation (Q.V2_Ready));
   pragma Assert
     (Q.V2_Can_Acknowledge (Q.V2_Sent)
      and then Q.V2_Can_Acknowledge (Q.V2_Delivered)
      and then Q.V2_Can_Acknowledge (Q.V2_Terminal)
      and then not Q.V2_Can_Acknowledge (Q.V2_Ready)
      and then not Q.V2_Can_Acknowledge (Q.V2_Egress_3)
      and then not Q.V2_Needs_Startup_Recovery (Q.V2_Ready));
   --  Three folders may delete a payload, and they are the only three
   --  places in the program where one stops existing.
   for S in Q.V2_Spool_State loop
      pragma Assert
        (Q.V2_Can_Acknowledge (S) = (S in Q.V2_Final_State));
   end loop;
   pragma Assert (Q.V2_State_Uses_Minute_Bucket (Q.V2_Scheduling));
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Scheduling) = "scheduling");
   --  What comes from a peer is cleaned first, what is written here is
   --  already canonical; ingress has one exit and it is validation.
   pragma Assert
     (Q.V2_Transition_Allowed
        (Q.V2_Tmp, Q.V2_Ingress, Q.V2_Publish_Untrusted)
      and then Q.V2_Transition_Allowed
        (Q.V2_Tmp, Q.V2_Validation, Q.V2_Publish_Trusted_Ready)
      and then Q.V2_Transition_Allowed
        (Q.V2_Ingress, Q.V2_Validation, Q.V2_Sanitize_Validation)
      and then Q.V2_Transition_Allowed
        (Q.V2_Validation, Q.V2_Scheduling, Q.V2_Validate_Scheduled)
      and then not Q.V2_Transition_Allowed
        (Q.V2_Ingress, Q.V2_Terminal, Q.V2_Validate_Invalid)
      and then not Q.V2_Transition_Allowed
        (Q.V2_Ingress, Q.V2_Ready, Q.V2_Validate_Passed));
   pragma Assert (Q.V2_State_Uses_Month_Bucket (Q.V2_Terminal));
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Terminal) = "terminal");
   --  Every terminal reason ends in the one terminal state.
   pragma Assert
     (Q.V2_Transition_Allowed (Q.V2_Ready, Q.V2_Terminal, Q.V2_Work_Permanent)
      and then Q.V2_Transition_Allowed
        (Q.V2_Scheduling, Q.V2_Terminal, Q.V2_Work_Exhausted)
      and then Q.V2_Transition_Allowed
        (Q.V2_Ready, Q.V2_Terminal, Q.V2_Work_Invalid));

   --  Every legal persisted transition has one closed, named reason, and no
   --  named reason authorizes an unlisted transition.
   for From_State in Q.V2_Spool_State loop
      for To_State in Q.V2_Spool_State loop
         pragma Assert
           (Q.V2_Legal_Move (From_State, To_State) =
              (for some Reason in Q.V2_Transition_Reason =>
                 Q.V2_Transition_Allowed
                   (From_State, To_State, Reason)));
      end loop;
   end loop;
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Tmp, Q.V2_Ready, Q.V2_Publish_Untrusted));
   --  One worker, one folder.  The scheduler reads scheduling and
   --  nothing else, and only once the hour written in the payload has
   --  come; the ready worker cannot reach into it.
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Scheduling, Q.V2_Scheduling, 101, 100));
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Scheduling, Q.V2_Scheduling, 100, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Ready, Q.V2_Scheduling, 100, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Ready, Q.V2_Ingress, 0, 100));
   --  Validation: sanitized input waits in validation, is claimed only by
   --  the validator, and passes into ready; a control that fails goes to
   --  quarantine.
   pragma Assert
     (Q.V2_State_Directory_Name (Q.V2_Validation) = "validation");
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Validation, Q.V2_Validation, 0, 0));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Validation, Q.V2_Ready, 0, 0));
   pragma Assert (not Q.V2_Can_Claim (Q.V2_Ready, Q.V2_Validation, 0, 100));
   pragma Assert
     (Q.V2_Transition_Allowed
        (Q.V2_Ingress, Q.V2_Validation, Q.V2_Sanitize_Validation));
   pragma Assert
     (Q.V2_Transition_Allowed
        (Q.V2_Validation, Q.V2_Ready, Q.V2_Validate_Passed));
   pragma Assert
     (Q.V2_Transition_Allowed
        (Q.V2_Validation, Q.V2_Terminal, Q.V2_Validate_Invalid));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Ready, Q.V2_Validation, Q.V2_Validate_Passed));
   pragma Assert
     (not Q.V2_State_Uses_Generation (Q.V2_Validation)
      and then not Q.V2_State_Uses_Minute_Bucket (Q.V2_Validation)
      and then not Q.V2_Needs_Startup_Recovery (Q.V2_Validation));

   --  User partitions are canonical, reversible base32hex over valid UTF-8.
   pragma Assert (Q.V2_User_Partition ("uriel") = "p-u-elp6ipbc");
   pragma Assert (Q.Valid_V2_User_Partition (Q.V2_User_Partition ("uriel")));
   pragma Assert (Q.V2_UID_From_Partition (Q.V2_User_Partition ("uriel")) =
                    "uriel");
   pragma Assert (Q.Valid_V2_UID_Bytes (UTF8_UID));
   pragma Assert (Q.V2_UID_From_Partition (Q.V2_User_Partition (UTF8_UID)) =
                    UTF8_UID);
   pragma Assert (not Q.Valid_V2_UID_Bytes (String'(1 => Character'Val (0))));
   pragma Assert
     (not Q.Valid_V2_UID_Bytes
        (String'(1 => Character'Val (16#C0#),
                 2 => Character'Val (16#80#))));
   pragma Assert (not Q.Valid_V2_User_Partition ("p-u-ELT6ISBC"));
   pragma Assert (Q.Valid_V2_UID_Bytes (Max_UID));
   pragma Assert (not Q.Valid_V2_UID_Bytes (Long_UID));
   pragma Assert (Q.V2_User_Partition (Max_UID)'Length = 209);
   pragma Assert
     (not Q.Valid_V2_UID_Bytes
        (String'(1 => Character'Val (16#ED#),
                 2 => Character'Val (16#A0#),
                 3 => Character'Val (16#80#))));
   pragma Assert
     (not Q.Valid_V2_UID_Bytes
        (String'(1 => Character'Val (16#F4#),
                 2 => Character'Val (16#90#),
                 3 => Character'Val (16#80#),
                 4 => Character'Val (16#80#))));

   --  Logical identities are either absent or one lowercase SHA-256 value.
   pragma Assert (Q.Valid_V2_Logical_ID (""));
   pragma Assert (Q.Valid_V2_Logical_ID (Zero_Hash));
   pragma Assert (not Q.Valid_V2_Logical_ID (Zero_Hash (1 .. 63)));
   pragma Assert
     (Q.Decide_V2_Logical_Identity (Zero_Hash, Q.V2_Logical_Live) =
        Q.V2_Already_Present);
   pragma Assert
     (Q.Decide_V2_Logical_Identity
        (Zero_Hash, Q.V2_Logical_Acquired_Quarantine) =
        Q.V2_Previously_Quarantined);
   pragma Assert (Q.V2_Logical_Domain_Arity (Q.V2_Instance_Probe) = 1);
   for Left in Q.V2_Logical_Domain loop
      for Right in Q.V2_Logical_Domain loop
         if Left /= Right then
            pragma Assert
              (Q.V2_Logical_Domain_Name (Left) /=
                 Q.V2_Logical_Domain_Name (Right));
         end if;
      end loop;
   end loop;

   --  Envelope form, source, state, principal and authentication are one
   --  matrix.  Acquired data can never masquerade as trusted canonical work.
   pragma Assert
     (E.V2_State_Allows_Form (Q.V2_Ingress, E.Acquired_Form));
   pragma Assert
     (not E.V2_State_Allows_Form (Q.V2_Ready, E.Acquired_Form));
   pragma Assert
     (E.V2_Source_Allows_Form
        (E.ActivityPub_HTTP_Source, E.Acquired_Form));
   pragma Assert
     (not E.V2_Source_Allows_Form (E.Internal_Source, E.Acquired_Form));
   pragma Assert
     (E.V2_Envelope_Valid
        (State                 => Q.V2_Ingress,
         Form                  => E.Acquired_Form,
         Source                => E.ActivityPub_HTTP_Source,
         Scope                 => E.Global_Scope,
         Kind                  => E.Input_Job,
         UID_Length            => 0,
         Verified_Key_Length   => 32,
         Logical_ID            => Zero_Hash,
         Sanitization_Schema   => 0,
         Sanitization_Attempts => 0,
         Has_Raw               => True,
         Has_Data              => False));
   pragma Assert
     (not E.V2_Envelope_Valid
        (State                 => Q.V2_Ready,
         Form                  => E.Acquired_Form,
         Source                => E.ActivityPub_HTTP_Source,
         Scope                 => E.Global_Scope,
         Kind                  => E.Input_Job,
         UID_Length            => 0,
         Verified_Key_Length   => 32,
         Logical_ID            => Zero_Hash,
         Sanitization_Schema   => 0,
         Sanitization_Attempts => 0,
         Has_Raw               => True,
         Has_Data              => False));
   pragma Assert
     (E.V2_Envelope_Valid
        (State                 => Q.V2_Ready,
         Form                  => E.Canonical_Form,
         Source                => E.Internal_Source,
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID_Length            => 5,
         Verified_Key_Length   => 0,
         Logical_ID            => "",
         Sanitization_Schema   => 1,
         Sanitization_Attempts => 0,
         Has_Raw               => False,
         Has_Data              => True));
   pragma Assert (E.Is_Forbidden_V2_Top_Level_Field ("seckey"));
   pragma Assert (E.Is_Forbidden_V2_Top_Level_Field ("ntid"));
   pragma Assert (E.Valid_Request_Host ("example.net"));
   pragma Assert (E.Valid_Request_Host ("example.net:443"));
   pragma Assert (E.Valid_Request_Host ("[2001:db8::1]:443"));
   pragma Assert (not E.Valid_Request_Host ("example.net:65536"));
   pragma Assert (not E.Valid_Request_Host ("-example.net"));
   pragma Assert (not E.Valid_Request_Host ("example..net"));
   pragma Assert (E.Looks_Like_Legacy_IPv4_Literal ("127.0.0.1"));
   pragma Assert (E.Looks_Like_Legacy_IPv4_Literal ("2130706433"));
   pragma Assert (E.Looks_Like_Legacy_IPv4_Literal ("017700000001"));
   pragma Assert (E.Looks_Like_Legacy_IPv4_Literal ("0x7f000001"));
   pragma Assert (E.Looks_Like_Legacy_IPv4_Literal ("0x7f.0.0.1"));
   pragma Assert (not E.Looks_Like_Legacy_IPv4_Literal ("example.net"));
   pragma Assert (not E.Looks_Like_Legacy_IPv4_Literal ("123.example"));
   pragma Assert (not E.Looks_Like_Legacy_IPv4_Literal ("127..1"));
   pragma Assert (E.Valid_Request_Target ("/inbox?a=1", True));
   pragma Assert (not E.Valid_Request_Target ("/inbox?a=1", False));
   pragma Assert (not E.Valid_Request_Target ("https://example.net", True));
   pragma Assert (E.Request_Path_Matches_URI ("/inbox?a=1", "/inbox"));
   pragma Assert (not E.Request_Path_Matches_URI ("/inbox?a=1", "/other"));
   pragma Assert
     (E.V2_Envelope_Valid
        (State                 => Q.V2_Ready,
         Form                  => E.Canonical_Form,
         Source                => E.Legacy_Import_Source,
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID_Length            => 5,
         Verified_Key_Length   => 0,
         Logical_ID            => "",
         Sanitization_Schema   => 1,
         Sanitization_Attempts => 3,
         Has_Raw               => False,
         Has_Data              => True));
   pragma Assert
     (not E.V2_Envelope_Valid
        (State                 => Q.V2_Ready,
         Form                  => E.Canonical_Form,
         Source                => E.Legacy_Import_Source,
         Scope                 => E.User_Scope,
         Kind                  => E.Message_Job,
         UID_Length            => 5,
         Verified_Key_Length   => 0,
         Logical_ID            => "",
         Sanitization_Schema   => 1,
         Sanitization_Attempts => 4,
         Has_Raw               => False,
         Has_Data              => True));
   for State in Q.V2_Spool_State loop
      for Form in E.Envelope_Form loop
         pragma Assert
           (E.V2_State_Allows_Form (State, Form) =
              ((Form = E.Acquired_Form
                and then
                  State in Q.V2_Tmp | Q.V2_Validation | Q.V2_Ingress
                           | Q.V2_Tarpit | Q.V2_Terminal)
               or else
                 --  Canonical is everywhere past sanitization, the two
                 --  doors and their waiting rooms included.  Listing
                 --  the states instead was already wrong about the
                 --  four the table gained, and would have quarantined
                 --  every delivery the moment it was claimed.
                 (Form = E.Canonical_Form
                  and then State /= Q.V2_Ingress)));
      end loop;
   end loop;
   for Source in E.Envelope_Source loop
      for Form in E.Envelope_Form loop
         pragma Assert
           (E.V2_Source_Allows_Form (Source, Form) =
              ((Form = E.Acquired_Form
                and then
                  Source in E.ActivityPub_HTTP_Source
                              | E.Legacy_Verified_Input_Source)
               or else
                 (Form = E.Canonical_Form
                  and then
                    Source in E.ActivityPub_HTTP_Source
                                | E.ActivityPub_Derived_Source
                                | E.Legacy_Import_Source
                                | E.Internal_Source)));
      end loop;
   end loop;

   --  Limits and admission use subtraction-before-addition at their edges.
   pragma Assert (S.Max_ActivityPub_Raw_Body_Bytes = 262_144);
   pragma Assert (S.Max_Durable_Control_Bytes = 524_288);
   pragma Assert (S.Max_Global_Acquired_Files = 10_000);
   pragma Assert (S.Max_Authority_Acquired_Files = 512);
   pragma Assert
     (S.Decide_Admission (0, 0, 0, 0, 1) = S.Admission_Accepted);
   pragma Assert
     (S.Decide_Admission (10_000, 0, 0, 0, 1) =
        S.Admission_Global_Full);
   pragma Assert
     (S.Decide_Admission (0, 0, 512, 0, 1) = S.Admission_Source_Full);
   pragma Assert
     (S.Decide_Admission (0, 0, 0, 0, 524_289) =
        S.Admission_Invalid_Control_Size);
   pragma Assert
     (S.Decide_Admission
        (0, 1_073_741_824, 0, 0, 1) = S.Admission_Global_Full);
   pragma Assert
     (S.Decide_Admission
        (0, 0, 0, 134_217_728, 1) = S.Admission_Source_Full);
   pragma Assert (S.Next_Sanitization_Attempt (2) = (True, 3));
   pragma Assert (not S.Next_Sanitization_Attempt (3).Valid);
   pragma Assert
     (S.Charges_Raw_Admission (E.Acquired_Form, Q.V2_Terminal));
   pragma Assert
     (not S.Charges_Raw_Admission (E.Canonical_Form, Q.V2_Terminal));
   for Result in S.Last_Result loop
      pragma Assert (S.Valid_Last_Result_Name (S.Last_Result_Name (Result)));
      pragma Assert (S.Parse_Last_Result (S.Last_Result_Name (Result)) = Result);
      for Other in S.Last_Result loop
         if Result /= Other then
            pragma Assert
              (S.Last_Result_Name (Result) /= S.Last_Result_Name (Other));
         end if;
      end loop;
   end loop;
   pragma Assert (not S.Valid_Last_Result_Name ("invalid-envelope "));

   pragma Assert (Q.Valid_V2_Shard_Name ("0"));
   pragma Assert (Q.Valid_V2_Shard_Name ("F"));
   pragma Assert (not Q.Valid_V2_Shard_Name ("f"));
   pragma Assert
     (Q.Valid_V2_Control_File_Name ("1788361234567890-02F.json"));
   pragma Assert
     (Q.V2_Queue_ID_From_File_Name ("1788361234567890-02F.json") =
        "1788361234567890-02F");
   pragma Assert
     (not Q.Valid_V2_Control_File_Name ("1788361234567890-02f.json"));
   pragma Assert (Q.Valid_V2_Minute_Bucket ("20260907T0630Z"));
   pragma Assert (not Q.Valid_V2_Minute_Bucket ("20261307T0630Z"));
   pragma Assert (not Q.Valid_V2_Minute_Bucket ("20260907T2460Z"));
   pragma Assert (Q.Valid_V2_Month_Bucket ("202609"));
   pragma Assert (not Q.Valid_V2_Month_Bucket ("202600"));
   pragma Assert
     (Q.Parse_V2_Partition ("p-g") = Q.V2_Global_Work_Partition);
   pragma Assert
     (Q.Parse_V2_Partition (Q.V2_User_Partition ("uriel")) =
        Q.V2_User_Work_Partition);
   pragma Assert
     (Q.V2_Local_Partition ("", Q.V2_Local_Federated) = "p-l-g-f");
   pragma Assert
     (Q.Parse_V2_Partition
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Home)) =
        Q.V2_Local_Home_Partition);
   pragma Assert
     (Q.Parse_V2_Partition
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Notifications)) =
        Q.V2_Local_Notifications_Partition);
   pragma Assert
     (Q.Parse_V2_Partition
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Groups)) =
        Q.V2_Local_Groups_Partition);
   pragma Assert
     (Q.Parse_V2_Partition
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Authored)) =
        Q.V2_Local_Authored_Partition);
   pragma Assert
     (Q.V2_Local_Partition ("uriel", Q.V2_Local_Authored) =
        "p-l-u-elp6ipbc-a");
   pragma Assert
     (Q.V2_Partition_UID
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Home)) = "uriel");
   pragma Assert
     (Q.V2_Partition_UID
        (Q.V2_Local_Partition ("uriel", Q.V2_Local_Authored)) = "uriel");
   pragma Assert (not Q.Valid_V2_Partition ("p-l-u-uriel-h"));
   pragma Assert (not Q.Valid_V2_Partition ("p-l-u-elp6ipbc-x"));
   pragma Assert (not Q.Valid_V2_Partition ("p-l-g-n"));

   --  Lexical accounting rejects the first value beyond each exact bound;
   --  duplicate-name comparison consumes already escape-decoded names.
   pragma Assert (J.Enter_JSON_Value (32_767) = (True, 32_768));
   pragma Assert (not J.Enter_JSON_Value (32_768).Allowed);
   pragma Assert (J.Enter_Container (63) = (True, 64));
   pragma Assert (not J.Enter_Container (64).Allowed);
   pragma Assert
     (J.Add_Container_Entry (J.Object_Container, 4_095) = (True, 4_096));
   pragma Assert
     (not J.Add_Container_Entry (J.Object_Container, 4_096).Allowed);
   pragma Assert
     (J.Add_Container_Entry (J.Array_Container, 4_095) = (True, 4_096));
   pragma Assert
     (not J.Add_Container_Entry (J.Array_Container, 4_096).Allowed);
   pragma Assert
     (J.Decide_Duplicate_Key (True) = J.Duplicate_Key);
   pragma Assert
     (J.String_Length_Allowed (J.Acquired_Body_Base64_String, 349_528));
   pragma Assert
     (not J.String_Length_Allowed
        (J.Acquired_Body_Base64_String, 349_529));
   pragma Assert (W.Parent_Identity ("", "physical-parent") = "physical-parent");
   pragma Assert (W.Parent_Identity ("logical-parent", "physical-parent") = "logical-parent");

   --  A filesystem outage must never masquerade as cancellation. Evidence
   --  about a cached object cannot override an indeterminate schedule probe.
   for Read_OK in Boolean loop
      for Owned in Boolean loop
         pragma Assert
           (W.Decide_Scheduled_Content
              (True, F.Probe_Indeterminate, Read_OK, Owned) =
                W.Retry_Scheduled_Content);
         pragma Assert
           (W.Decide_Scheduled_Content
              (True, F.Probe_Missing, Read_OK, Owned) =
                W.Acknowledge_Cancelled_Content);
         for Probe in F.Path_Probe_Status loop
            pragma Assert
              (W.Decide_Scheduled_Content (False, Probe, Read_OK, Owned) =
                 W.Reject_Scheduled_Content);
         end loop;
      end loop;
   end loop;
   pragma Assert
     (W.Decide_Scheduled_Content (True, F.Probe_Present, True, True) =
        W.Deliver_Scheduled_Content);
   pragma Assert
     (W.Decide_Scheduled_Content (True, F.Probe_Present, True, False) =
        W.Reject_Scheduled_Content);
   pragma Assert
     (W.Decide_Scheduled_Content (True, F.Probe_Present, False, True) =
        W.Retry_Scheduled_Content);
   --  Staging is not a state a control is in, and the end is the one
   --  it stops in; everything between is somebody's job.  The first of
   --  those is now a fact about the type rather than an answer the
   --  question gives, so it is checked as one -- the question can no
   --  longer be asked about tmp at all.
   --  tmp is a folder with a thread, so it is on the worker side of
   --  the split and the index holds it like any other.
   pragma Assert (Q.V2_Tmp in Q.V2_Worker_Folder);
   pragma Assert (not Q.V2_Is_Schedulable (Q.V2_Terminal));
   --  Asserted state by state, so that a state added to the table
   --  without a decision about who picks it up is a failing build
   --  rather than a directory nobody reads.
   for S in Q.V2_Spool_State loop
      pragma Assert
        (Q.V2_Is_Schedulable (S) = (S in Q.V2_Worker_Folder));
   end loop;
   --  The three final folders hold payloads nobody schedules and
   --  nobody claims: their own job deletes them by age.
   pragma Assert (not Q.V2_Is_Schedulable (Q.V2_Sent));
   pragma Assert (not Q.V2_Is_Schedulable (Q.V2_Delivered));

   --  Nothing is claimable that the index would refuse to hold.  The
   --  proof says this for every timestamp; here it is exercised at the
   --  boundary, due exactly now and one microsecond late.
   --  A worker reads one folder: the only payload it may take is one
   --  in that folder, and for the four timed folders only once its
   --  hour has come.
   for Folder in Q.V2_Worker_Folder loop
      for S in Q.V2_Spool_State loop
         for Due in Q.V2_Timestamp range 99 .. 101 loop
            pragma Assert
              (Q.V2_Can_Claim (Folder, S, Due, 100) =
                 (Folder = S
                  and then (if Q.V2_Is_Timed (S) then Due <= 100)));
            pragma Assert
              (if Q.V2_Can_Claim (Folder, S, Due, 100) then
                 Q.V2_Is_Schedulable (S));
         end loop;
      end loop;
   end loop;

   --  Each folder takes from itself, a waiting room once the hour has
   --  come, and from nobody else.  Remote and local are two stages
   --  precisely so that a peer being down and storage being down cannot
   --  be mistaken for each other; a lane's door does not read its room,
   --  nor another lane.
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Egress_2, Q.V2_Egress_2, 0, 0));
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Deferred_2, Q.V2_Deferred_2, 100, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Deferred_2, Q.V2_Deferred_2, 101, 100));
   pragma Assert
     (not Q.V2_Can_Claim
        (Q.V2_Egress_2, Q.V2_Deferred_2, 0, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Egress_2, Q.V2_Egress_3, 0, 0));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Egress_2, Q.V2_Local, 0, 0));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Egress_2, Q.V2_Stalled, 0, 100));
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Local, Q.V2_Local, 0, 0));
   pragma Assert
     (Q.V2_Can_Claim (Q.V2_Stalled, Q.V2_Stalled, 100, 100));
   pragma Assert
     (not Q.V2_Can_Claim
        (Q.V2_Local, Q.V2_Stalled, 101, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Local, Q.V2_Egress_0, 0, 0));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Local, Q.V2_Deferred_0, 0, 100));

   --  The tarpit stays the dispatcher's, not a door's: a delay we chose
   --  to apply is not a delivery that failed.
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Egress_5, Q.V2_Scheduling, 0, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Local, Q.V2_Scheduling, 0, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Ready, Q.V2_Egress_5, 0, 100));
   pragma Assert
     (not Q.V2_Can_Claim (Q.V2_Ready, Q.V2_Local, 0, 100));
   --  A control reaches its door from wherever it happens to be when
   --  the door becomes relevant: straight from ingress if it is already
   --  due, from waiting when its hour comes, and from ready, which is
   --  where an older version left outbound controls and where they must
   --  still be able to leave from after an upgrade.
   for S in Q.V2_Spool_State loop
      for L in Q.V2_Lane loop
         pragma Assert
           (Q.V2_Transition_Allowed
              (S, Q.V2_Egress_Of (L), Q.V2_Dispatch_Remote) =
              (S in Q.V2_Tmp | Q.V2_Ingress | Q.V2_Ready | Q.V2_Scheduling));
      end loop;
      pragma Assert
        (Q.V2_Transition_Allowed (S, Q.V2_Local, Q.V2_Dispatch_Local) =
           (S in Q.V2_Tmp | Q.V2_Ingress | Q.V2_Ready | Q.V2_Scheduling));
   end loop;

   --  A canonical envelope is legal everywhere past sanitization, and
   --  an acquired one only where input is still untrusted.  A control
   --  routed to a door carries a canonical envelope: saying otherwise
   --  quarantines every delivery at the moment it is claimed.
   for S in Q.V2_Spool_State loop
      pragma Assert
        (E.V2_State_Allows_Form (S, E.Canonical_Form) =
           (S /= Q.V2_Ingress));
      pragma Assert (not E.V2_State_Allows_Form (S, E.Unknown_Form));
   end loop;
   pragma Assert (E.V2_State_Allows_Form (Q.V2_Egress_7, E.Canonical_Form));
   pragma Assert (E.V2_State_Allows_Form (Q.V2_Local, E.Canonical_Form));
   pragma Assert (E.V2_State_Allows_Form (Q.V2_Deferred_7, E.Canonical_Form));
   pragma Assert (E.V2_State_Allows_Form (Q.V2_Stalled, E.Canonical_Form));

   --  A lane's failures wait in that lane's room, and its room sends
   --  them back to that lane's door.  Crossing over is not a
   --  transition: storage being down can never file a control among
   --  the unreachable peers, and no control changes lane.
   for S in Q.V2_Spool_State loop
      for L in Q.V2_Lane loop
         pragma Assert
           (Q.V2_Transition_Allowed
              (S, Q.V2_Deferred_Of (L), Q.V2_Delivery_Transient) =
                (S = Q.V2_Egress_Of (L)));
         pragma Assert
           (Q.V2_Transition_Allowed
              (S, Q.V2_Egress_Of (L), Q.V2_Deferred_Due) =
                (S = Q.V2_Deferred_Of (L)));
      end loop;
      pragma Assert
        (Q.V2_Transition_Allowed
           (S, Q.V2_Stalled, Q.V2_Local_Storage_Unavailable) =
             (S in Q.V2_Local | Q.V2_Stalled));
   end loop;
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Local, Q.V2_Deferred_1, Q.V2_Delivery_Transient));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Egress_1, Q.V2_Stalled, Q.V2_Local_Storage_Unavailable));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Egress_1, Q.V2_Deferred_2, Q.V2_Delivery_Transient));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Deferred_2, Q.V2_Egress_1, Q.V2_Deferred_Due));
   --  Audience (doc/audience.md): four doors beside the lanes, routed
   --  from where a delivery is routed, out to sent or terminal only.
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Audience_0) = "audience-0");
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Audience_3) = "audience-3");
   for L in Q.V2_Lane loop
      pragma Assert (Q.V2_Audience_Of (Q.V2_Lane_Of (Q.V2_Audience_Of (L)))
                     = Q.V2_Audience_Of (L));
      pragma Assert
        (Q.V2_Transition_Allowed
           (Q.V2_Ready, Q.V2_Audience_Of (L), Q.V2_Dispatch_Audience));
   end loop;
   for D in Q.V2_Audience_State loop
      pragma Assert (D in Q.V2_Worker_Folder and then not Q.V2_Is_Timed (D));
      pragma Assert
        (Q.V2_Transition_Allowed (Q.V2_Scheduling, D, Q.V2_Dispatch_Audience)
         and then Q.V2_Transition_Allowed (D, Q.V2_Sent, Q.V2_Delivery_Sent)
         and then Q.V2_Transition_Allowed
           (D, Q.V2_Terminal, Q.V2_Work_Permanent)
         and then Q.V2_Transition_Allowed
           (D, Q.V2_Terminal, Q.V2_Work_Exhausted)
         and then Q.V2_Transition_Allowed
           (D, Q.V2_Terminal, Q.V2_Audience_Expired)
         and then Q.V2_Transition_Allowed (D, Q.V2_Terminal, Q.V2_Invalid)
         and then Q.V2_Transition_Allowed
           (D, Q.V2_Terminal, Q.V2_Startup_Invalid));
      pragma Assert
        (not Q.V2_Transition_Allowed (D, Q.V2_Deferred_0, Q.V2_Delivery_Transient)
         and then not Q.V2_Transition_Allowed
           (D, Q.V2_Egress_0, Q.V2_Dispatch_Remote)
         and then not Q.V2_Transition_Allowed
           (D, Q.V2_Scheduling, Q.V2_Work_Transient));
   end loop;
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Ready, Q.V2_Terminal, Q.V2_Audience_Expired)
      and then not Q.V2_Transition_Allowed
        (Q.V2_Egress_0, Q.V2_Terminal, Q.V2_Audience_Expired)
      and then not Q.V2_Transition_Allowed
        (Q.V2_Ready, Q.V2_Audience_1, Q.V2_Dispatch_Remote));
   --  The lanes are eight folders with their own names.
   pragma Assert (Q.V2_State_Directory_Name (Q.V2_Egress_0) = "egress-0");
   pragma Assert
     (Q.V2_State_Directory_Name (Q.V2_Deferred_7) = "deferred-7");
   for L in Q.V2_Lane loop
      pragma Assert (Q.V2_Lane_Of (Q.V2_Egress_Of (L)) = L);
      pragma Assert (Q.V2_Lane_Of (Q.V2_Deferred_Of (L)) = L);
   end loop;
   --  A host's lane does not depend on how its letters are written.
   pragma Assert
     (Q.V2_Lane_Of_Host ("Example.ORG") = Q.V2_Lane_Of_Host ("example.org"));
   --  The smoke test computes lanes in Python; these are its values.
   pragma Assert (Q.V2_Lane_Of_Host ("localhost.localdomain") = 3);
   pragma Assert (Q.V2_Lane_Of_Host ("mastodon.uno") = 0);

   --  Work that could not reach another machine waits with the
   --  unreachable peers, and only work does: a delivery has its own
   --  reason.  Its hour brings it back to ready, never out by egress.
   for S in Q.V2_Spool_State loop
      for L in Q.V2_Lane loop
         pragma Assert
           (Q.V2_Transition_Allowed
              (S, Q.V2_Deferred_Of (L), Q.V2_Remote_Work_Transient) =
                (S in Q.V2_Ready | Q.V2_Scheduling));
      end loop;
      pragma Assert
        (Q.V2_Transition_Allowed
           (S, Q.V2_Ready, Q.V2_Deferred_Work_Due) =
             (S in Q.V2_Deferred_State));
   end loop;
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Deferred_4, Q.V2_Egress_4, Q.V2_Deferred_Work_Due));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Egress_4, Q.V2_Deferred_4, Q.V2_Remote_Work_Transient));

   --  Validation is not a door and never was: it holds untrusted input
   --  on its way to being trusted, and an input job is neither an
   --  outbound delivery nor a local one.
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Validation, Q.V2_Egress_0, Q.V2_Dispatch_Remote));
   pragma Assert
     (not Q.V2_Transition_Allowed
        (Q.V2_Validation, Q.V2_Local, Q.V2_Dispatch_Local));
   --  A job delivers to somebody or it does not, and the kind says
   --  which before the control has moved once.  Deliberately narrow:
   --  a remote fetch uses the network without delivering anything, and
   --  is internal work until somebody decides otherwise.
   --  Every kind names a state.  There is no value meaning "none": a
   --  kind whose state was left unsaid used to fall through the last
   --  branch of the caller and reach terminal without a rule.
   pragma Assert
     (E.V2_State_For_Kind (E.Output_Job, 6) = Q.V2_Egress_6);
   pragma Assert
     (E.V2_State_For_Kind (E.Local_Delivery_Job, 6) = Q.V2_Local);
   pragma Assert
     (E.V2_State_For_Kind (E.Local_Action_Job, 6) = Q.V2_Local);
   for K in E.Job_Kind loop
      pragma Assert
        (E.V2_State_For_Kind (K, 1)
           in Q.V2_Egress_1 | Q.V2_Local | Q.V2_Terminal);
      pragma Assert
        ((E.V2_State_For_Kind (K, 1) = Q.V2_Terminal) =
           (K not in E.Output_Job | E.Local_Delivery_Job
                  | E.Local_Action_Job));
   end loop;
   --  The tarpit.  A host nobody has reacted to scores at the base rate
   --  and is never delayed, which is also what every caller that has
   --  not been taught about the score still passes.
   pragma Assert (T.Shit ((Base_Rate => 120, others => <>)) = 120);
   pragma Assert
     (T.Next_Delay_Seconds ((Base_Rate => 120, others => <>), 0) = 0);

   --  One dislike is not certainty.  The prior holds it near a tenth,
   --  and the arithmetic does that rather than a threshold.
   pragma Assert
     (T.Shit ((Dislikes => 1, Base_Rate => 120, others => <>)) = 1_018);

   --  Below half, nothing, and the line sits where the evidence
   --  genuinely turns: nine dislikes and no likes is not yet half.
   pragma Assert
     (T.Shit ((Dislikes => 9, Base_Rate => 120, others => <>)) = 4_800);
   pragma Assert
     (T.Score_Delay_Seconds
        ((Dislikes => 9, Base_Rate => 120, others => <>)) = 0);
   pragma Assert
     (T.Shit ((Dislikes => 10, Base_Rate => 120, others => <>)) = 5_060);
   pragma Assert
     (T.Score_Delay_Seconds
        ((Dislikes => 10, Local_Users => 20, Base_Rate => 120,
          others => <>)) > 0);

   --  Likes pull back for real, and they are not a separate rule.
   pragma Assert
     (T.Shit ((Likes => 10, Dislikes => 30, Base_Rate => 120,
               others => <>)) = 6_024);

   --  Breadth: one person cannot do this, three can, at any size.
   for Users in 0 .. 200 loop
      pragma Assert
        (T.Breadth_Met ((Dislike_Voters => 3, Local_Users => Users,
                         others => <>)));
   end loop;
   pragma Assert
     (T.Breadth_Met ((Dislike_Voters => 1, Local_Users => 1,
                      others => <>)));
   pragma Assert
     (not T.Breadth_Met ((Dislike_Voters => 1, Local_Users => 20,
                          others => <>)));
   pragma Assert
     (T.Breadth_Met ((Dislike_Voters => 2, Local_Users => 8,
                      others => <>)));
   pragma Assert
     (not T.Breadth_Met ((Dislike_Voters => 0, Local_Users => 1,
                          others => <>)));

   --  The case the whole guard exists for: one furious reader on a
   --  twenty-person instance, fifty dislikes, a score of four fifths --
   --  and not one second of delay imposed on the other nineteen.
   pragma Assert
     (T.Shit ((Dislikes => 50, Base_Rate => 120, others => <>)) = 8_353);
   pragma Assert
     (T.Next_Delay_Seconds
        ((Dislikes => 50, Dislike_Voters => 1, Local_Users => 20,
          Base_Rate => 120, others => <>), 0) = 0);
   pragma Assert
     (T.Next_Delay_Seconds
        ((Dislikes => 50, Dislike_Voters => 3, Local_Users => 20,
          Base_Rate => 120, others => <>), 0) > 0);

   --  Opacity is a separate reason and keeps its own flat term; when a
   --  host is both, the longer wait wins.
   pragma Assert
     (T.Next_Delay_Seconds ((Instance_Is_Opaque => True, others => <>), 0) =
        T.Opaque_Instance_Delay_Seconds);
   pragma Assert
     (T.Next_Delay_Seconds
        ((Instance_Is_Opaque => True, Dislikes => 50, Dislike_Voters => 3,
          Local_Users => 20, Base_Rate => 120, others => <>), 0) >
        T.Opaque_Instance_Delay_Seconds);

   --  Under five readers the score delays nothing, whatever it says.
   --  Not because one reader cannot be trusted, but because on an
   --  instance that small that reader is the admin and already holds
   --  the nuke: there is nothing to democratise about one decision.
   for Users in 0 .. 4 loop
      pragma Assert
        (not T.Score_Applies
           ((Local_Users => Users, others => <>)));
      pragma Assert
        (T.Next_Delay_Seconds
           ((Dislikes => 200, Dislike_Voters => Users,
             Local_Users => Users, Base_Rate => 120,
             others => <>), 0) = 0);
   end loop;
   for Users in 5 .. 200 loop
      pragma Assert
        (T.Score_Applies ((Local_Users => Users, others => <>)));
   end loop;

   --  Opacity is not a verdict and is unaffected by how few readers
   --  there are: a host we cannot see is held on an instance of one.
   pragma Assert
     (T.Next_Delay_Seconds
        ((Instance_Is_Opaque => True, Local_Users => 1,
          others => <>), 0) = T.Opaque_Instance_Delay_Seconds);

   --  Nothing ever exceeds the term, and the term always ends.
   for D in 0 .. 400 loop
      pragma Assert
        (T.Next_Delay_Seconds
           ((Dislikes => D, Dislike_Voters => 3, Local_Users => 20,
             Base_Rate => 120, others => <>), 0) <= T.Max_Hold_Seconds);
   end loop;
   pragma Assert
     (T.Next_Delay_Seconds
        ((Dislikes => 400, Dislike_Voters => 3, Local_Users => 20,
          Base_Rate => 120, others => <>), T.Max_Hold_Seconds) = 0);
end Dasyure_Spool_V2_Policy_Selftest;
