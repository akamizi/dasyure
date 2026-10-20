with Stabbypossum_Delete_Evidence_Helpers;

package Stabbypossum_Local_Delivery_Emission_Helpers
  with SPARK_Mode
is
   pragma Pure;
   use type Stabbypossum_Delete_Evidence_Helpers.Evidence_State;

   type Authored_Mutation_Action is
     (Skip_Authored, Upsert_Authored, Delete_Authored);

   Pending_Status_Update_Field : constant String :=
     "instance_pending_local_status_update";
   Pending_Status_Update_Value : constant String := "apply";

   type Pending_Status_Update_Action is
     (Ordinary_Message, Apply_Pending_Status_Update,
      Reject_Pending_Status_Update);

   type Boost_Mutation_Action is
     (Skip_Boost, Upsert_Boost, Delete_Boost, Retry_Boost);

   function Decide_Boost
     (Activity_Is_Announce : Boolean;
      Activity_Is_Undo     : Boolean;
      Object_Is_Announce   : Boolean;
      Activity_Is_Owned    : Boolean;
      Activity_Is_Public   : Boolean;
      Has_Activity_ID      : Boolean;
      Has_Target_ID        : Boolean;
      Target_Evidence      : Stabbypossum_Delete_Evidence_Helpers.Evidence_State;
      Target_Is_Status     : Boolean) return Boost_Mutation_Action
   with
     Global => null,
     Post =>
       Decide_Boost'Result =
         (if Activity_Is_Undo
            and Object_Is_Announce
            and Activity_Is_Owned
            and Activity_Is_Public
            and Has_Activity_ID
            and Has_Target_ID
          then Delete_Boost
          elsif Activity_Is_Announce
            and Activity_Is_Owned
            and Activity_Is_Public
            and Has_Activity_ID
            and Has_Target_ID
          then
            (if Target_Evidence =
                  Stabbypossum_Delete_Evidence_Helpers.Evidence_Live
               and Target_Is_Status
             then Upsert_Boost
             elsif Target_Evidence in
                 Stabbypossum_Delete_Evidence_Helpers.Evidence_Absent
                 | Stabbypossum_Delete_Evidence_Helpers.Evidence_Lookup_Error
             then Retry_Boost
             else Skip_Boost)
          else Skip_Boost);

   function Should_Publish_Federated_Status
     (Object_Is_Public   : Boolean;
      Account_Is_Private : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Should_Publish_Federated_Status'Result =
         (Object_Is_Public and not Account_Is_Private);

   function Decide_Pending_Status_Update
     (Field_Present           : Boolean;
      Envelope_Is_Internal     : Boolean;
      Field_Value_Is_Valid    : Boolean;
      Activity_Is_Update      : Boolean;
      Activity_Actor_Is_Owner : Boolean;
      Activity_ID_Is_Local    : Boolean;
      Object_Is_Status        : Boolean;
      Object_Is_Owned         : Boolean;
      Object_ID_Is_Local      : Boolean) return Pending_Status_Update_Action
   with
     Global => null,
     Post =>
       Decide_Pending_Status_Update'Result =
         (if not Field_Present then Ordinary_Message
          elsif Field_Value_Is_Valid
            and Envelope_Is_Internal
            and Activity_Is_Update
            and Activity_Actor_Is_Owner
            and Activity_ID_Is_Local
            and Object_Is_Status
            and Object_Is_Owned
            and Object_ID_Is_Local
          then Apply_Pending_Status_Update
          else Reject_Pending_Status_Update);

   function Decide_Authored
     (Activity_Is_Create_Or_Update : Boolean;
      Activity_Is_Delete           : Boolean;
      Object_Is_Status             : Boolean;
      Object_Is_Owned              : Boolean;
      Object_Is_Public             : Boolean;
      Has_Object_ID                : Boolean) return Authored_Mutation_Action
   with
     Global => null,
     Post =>
       (if Decide_Authored'Result = Upsert_Authored then
          Activity_Is_Create_Or_Update
          and Object_Is_Status
          and Object_Is_Owned
          and Object_Is_Public
          and Has_Object_ID
        elsif Decide_Authored'Result = Delete_Authored then
          Activity_Is_Delete and Object_Is_Owned and Has_Object_ID);

   function Local_Shared_Inbox_Required
     (Activity_Is_Create : Boolean;
      Activity_Is_Delete : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Local_Shared_Inbox_Required'Result =
         (not Activity_Is_Create and not Activity_Is_Delete);
end Stabbypossum_Local_Delivery_Emission_Helpers;
