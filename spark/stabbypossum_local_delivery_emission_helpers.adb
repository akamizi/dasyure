
package body Stabbypossum_Local_Delivery_Emission_Helpers
  with SPARK_Mode
is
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
   is
   begin
      if Activity_Is_Undo
        and then Object_Is_Announce
        and then Activity_Is_Owned
        and then Activity_Is_Public
        and then Has_Activity_ID
        and then Has_Target_ID
      then
         return Delete_Boost;
      elsif Activity_Is_Announce
        and then Activity_Is_Owned
        and then Activity_Is_Public
        and then Has_Activity_ID
        and then Has_Target_ID
      then
         if Target_Evidence =
           Stabbypossum_Delete_Evidence_Helpers.Evidence_Live
           and then Target_Is_Status
         then
            return Upsert_Boost;
         elsif Target_Evidence in
           Stabbypossum_Delete_Evidence_Helpers.Evidence_Absent
           | Stabbypossum_Delete_Evidence_Helpers.Evidence_Lookup_Error
         then
            return Retry_Boost;
         else
            return Skip_Boost;
         end if;
      else
         return Skip_Boost;
      end if;
   end Decide_Boost;

   function Should_Publish_Federated_Status
     (Object_Is_Public   : Boolean;
      Account_Is_Private : Boolean) return Boolean
   is
   begin
      return Object_Is_Public and then not Account_Is_Private;
   end Should_Publish_Federated_Status;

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
   is
   begin
      if not Field_Present then
         return Ordinary_Message;
      elsif Envelope_Is_Internal
        and then Field_Value_Is_Valid
        and then Activity_Is_Update
        and then Activity_Actor_Is_Owner
        and then Activity_ID_Is_Local
        and then Object_Is_Status
        and then Object_Is_Owned
        and then Object_ID_Is_Local
      then
         return Apply_Pending_Status_Update;
      else
         return Reject_Pending_Status_Update;
      end if;
   end Decide_Pending_Status_Update;

   function Decide_Authored
     (Activity_Is_Create_Or_Update : Boolean;
      Activity_Is_Delete           : Boolean;
      Object_Is_Status             : Boolean;
      Object_Is_Owned              : Boolean;
      Object_Is_Public             : Boolean;
      Has_Object_ID                : Boolean) return Authored_Mutation_Action
   is
   begin
      if Activity_Is_Delete and Object_Is_Owned and Has_Object_ID then
         return Delete_Authored;
      elsif Activity_Is_Create_Or_Update
        and Object_Is_Status
        and Object_Is_Owned
        and Object_Is_Public
        and Has_Object_ID
      then
         return Upsert_Authored;
      else
         return Skip_Authored;
      end if;
   end Decide_Authored;

   function Local_Shared_Inbox_Required
     (Activity_Is_Create : Boolean;
      Activity_Is_Delete : Boolean) return Boolean
   is
   begin
      return not Activity_Is_Create and not Activity_Is_Delete;
   end Local_Shared_Inbox_Required;
end Stabbypossum_Local_Delivery_Emission_Helpers;
