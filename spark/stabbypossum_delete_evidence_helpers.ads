with Stabbypossum_FS_Helpers;

package Stabbypossum_Delete_Evidence_Helpers
  with SPARK_Mode
is
   pragma Pure;
   use type Stabbypossum_FS_Helpers.Path_Probe_Status;

   type Evidence_State is
     (Evidence_Absent,
      Evidence_Live,
      Evidence_Deleted,
      Evidence_Lookup_Error);

   type Delete_Action is
     (Write_Delete_Evidence,
      Acknowledge_Delete_Evidence,
      Reject_Delete,
      Retry_Delete);

   type Upsert_Action is
     (Allow_Upsert,
      Reject_Upsert,
      Retry_Upsert);

   function Classify_Evidence
     (Read_Succeeded      : Boolean;
      Storage_Path_Status : Stabbypossum_FS_Helpers.Path_Probe_Status;
      Object_Is_Tombstone : Boolean) return Evidence_State
   with
     Global => null,
     Post =>
       Classify_Evidence'Result =
         (if Read_Succeeded
          then
            (if Object_Is_Tombstone
             then Evidence_Deleted else Evidence_Live)
          elsif Storage_Path_Status = Stabbypossum_FS_Helpers.Probe_Missing
          then Evidence_Absent
          else Evidence_Lookup_Error);

   function Decide_Delete
     (Evidence      : Evidence_State;
      Owner_Matches : Boolean) return Delete_Action
   with
     Global => null,
     Post =>
       Decide_Delete'Result =
         (case Evidence is
            when Evidence_Live =>
              (if Owner_Matches
               then Write_Delete_Evidence else Reject_Delete),
            when Evidence_Deleted =>
              (if Owner_Matches
               then Acknowledge_Delete_Evidence else Reject_Delete),
            when Evidence_Absent => Reject_Delete,
            when Evidence_Lookup_Error => Retry_Delete);

   function Decide_Upsert
     (Evidence  : Evidence_State;
      Is_Create : Boolean) return Upsert_Action
   with
     Global => null,
     Post =>
       Decide_Upsert'Result =
         (case Evidence is
            when Evidence_Live => Allow_Upsert,
            when Evidence_Absent =>
              (if Is_Create then Allow_Upsert else Reject_Upsert),
            when Evidence_Deleted => Reject_Upsert,
            when Evidence_Lookup_Error => Retry_Upsert);

   --  A Create/Announce replay never gains Update semantics merely because
   --  it carries a different body.  Once canonical evidence is live, its
   --  stored object is the only permissible projection source.
   function Use_Existing_Canonical
     (Evidence          : Evidence_State;
      Replace_Canonical : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Use_Existing_Canonical'Result =
         (Evidence = Evidence_Live and not Replace_Canonical);

   --  A network reflection/fetch is never an authority for locally authored
   --  content. Trusted internal C2S mutations do not use this decision.
   function Preserve_Local_Canonical
     (Evidence       : Evidence_State;
      Owner_Is_Local : Boolean) return Boolean
   with
     Global => null,
     Post => Preserve_Local_Canonical'Result =
       (Evidence = Evidence_Live and Owner_Is_Local);

end Stabbypossum_Delete_Evidence_Helpers;
