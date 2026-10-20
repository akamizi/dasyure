package body Stabbypossum_Delete_Evidence_Helpers
  with SPARK_Mode
is

   function Classify_Evidence
     (Read_Succeeded      : Boolean;
      Storage_Path_Status : Stabbypossum_FS_Helpers.Path_Probe_Status;
      Object_Is_Tombstone : Boolean) return Evidence_State
   is
   begin
      if Read_Succeeded then
         return
           (if Object_Is_Tombstone
            then Evidence_Deleted
            else Evidence_Live);
      elsif Storage_Path_Status = Stabbypossum_FS_Helpers.Probe_Missing then
         return Evidence_Absent;
      else
         return Evidence_Lookup_Error;
      end if;
   end Classify_Evidence;

   function Decide_Delete
     (Evidence      : Evidence_State;
      Owner_Matches : Boolean) return Delete_Action
   is
   begin
      case Evidence is
         when Evidence_Live =>
            return
              (if Owner_Matches then Write_Delete_Evidence else Reject_Delete);
         when Evidence_Deleted =>
            return
              (if Owner_Matches
               then Acknowledge_Delete_Evidence
               else Reject_Delete);
         when Evidence_Absent =>
            return Reject_Delete;
         when Evidence_Lookup_Error =>
            return Retry_Delete;
      end case;
   end Decide_Delete;

   function Decide_Upsert
     (Evidence  : Evidence_State;
      Is_Create : Boolean) return Upsert_Action
   is
   begin
      case Evidence is
         when Evidence_Live =>
            return Allow_Upsert;
         when Evidence_Absent =>
            return (if Is_Create then Allow_Upsert else Reject_Upsert);
         when Evidence_Deleted =>
            return Reject_Upsert;
         when Evidence_Lookup_Error =>
            return Retry_Upsert;
      end case;
   end Decide_Upsert;

   function Use_Existing_Canonical
     (Evidence          : Evidence_State;
      Replace_Canonical : Boolean) return Boolean
   is
   begin
      return Evidence = Evidence_Live and not Replace_Canonical;
   end Use_Existing_Canonical;

   function Preserve_Local_Canonical
     (Evidence       : Evidence_State;
      Owner_Is_Local : Boolean) return Boolean
   is
   begin
      return Evidence = Evidence_Live and Owner_Is_Local;
   end Preserve_Local_Canonical;

end Stabbypossum_Delete_Evidence_Helpers;
