with Ada.Strings.Unbounded;

with Stabbypossum_JSON;

with Stabbypossum_Local_Delivery_Helpers;

package Stabbypossum_Local_Delivery_State is
   subtype Timeline_Kind is
     Stabbypossum_Local_Delivery_Helpers.Timeline_Kind;
   subtype Mutation_Operation is
     Stabbypossum_Local_Delivery_Helpers.Mutation_Operation;

   type State_Target is private;

   function Create_Target
     (Storage_Root : String;
      Timeline     : Timeline_Kind;
      Owner        : String) return State_Target;

   function Is_Valid (Target : State_Target) return Boolean;

   type Entry_Metadata is record
      Entry_ID          : Ada.Strings.Unbounded.Unbounded_String;
      Object_ID         : Ada.Strings.Unbounded.Unbounded_String;
      Entry_Key         : Ada.Strings.Unbounded.Unbounded_String;
      Mutation_Key      : Ada.Strings.Unbounded.Unbounded_String;
      Revision          : Ada.Strings.Unbounded.Unbounded_String;
      Operation         : Mutation_Operation :=
        Stabbypossum_Local_Delivery_Helpers.Delete_Operation;
      Accounting_Generation : Natural := 0;
      Journal_Count_After : Natural := 0;
      Live_Count_After  : Natural := 0;
      High_Water_After  : Ada.Strings.Unbounded.Unbounded_String;
      Ambiguous         : Boolean := False;
      Valid             : Boolean := False;
   end record;

   type Read_Status is
     (State_Found,
      State_Missing,
      State_Invalid_Target,
      State_Invalid,
      State_IO_Error);

   procedure Lookup
     (Target    : State_Target;
      Entry_ID  : String;
      Object_ID : String;
      Metadata  : out Entry_Metadata;
      Status    : out Read_Status);

   procedure Lookup_Key
     (Target    : State_Target;
      Entry_Key : String;
      Metadata  : out Entry_Metadata;
      Status    : out Read_Status);

   procedure Read_Record
     (Target   : State_Target;
      Entry_ID : String;
      State_Record : out Stabbypossum_JSON.Value;
      Metadata : out Entry_Metadata;
      Status   : out Read_Status);

   type Write_Status is
     (State_Written,
      State_Already_Current,
      State_Write_Invalid_Target,
      State_Write_Invalid,
      State_Write_Conflict,
      State_Write_IO_Error);

   procedure Write_Record
     (Target   : State_Target;
      State_Record : Stabbypossum_JSON.Value;
      Metadata : Entry_Metadata;
      Status   : out Write_Status);

   --  Undo the aliases an interrupted Write_Record may have left behind.
   --  Only aliases naming Metadata.Entry_ID are removed, and only while no
   --  point record exists for that entry; shared (ambiguous) object aliases
   --  are always kept.
   procedure Rollback_Aliases
     (Target   : State_Target;
      Metadata : Entry_Metadata;
      Removed  : out Natural;
      Status   : out Write_Status);

   type Target_Metadata is record
      Generation : Natural := 0;
      Journal_Count : Natural := 0;
      Live_Count : Natural := 0;
      High_Water : Ada.Strings.Unbounded.Unbounded_String;
      Valid      : Boolean := False;
   end record;

   procedure Read_Target_Metadata
     (Target : State_Target;
      Value  : out Target_Metadata;
      Status : out Read_Status);

   procedure Write_Target_Metadata
     (Target : State_Target;
      Value  : Target_Metadata;
      Status : out Write_Status);

   --  Recompute target accounting from the authoritative latest per-entry
   --  point records without retaining identities or projections in RAM.
   --  This is used only while upgrading a target which has no ACTIVE marker.
   procedure Rebuild_Target_Metadata
     (Target       : State_Target;
      Record_Count : out Natural;
      Value        : out Target_Metadata;
      Status       : out Read_Status);

   --  Every latest point record of the target, one Process call each:
   --  its identities, its entry key, whether it is live, and the
   --  created_at of its projection ("" when it has none).  Status is
   --  State_Found once the whole folder was read; a record that does not
   --  read is not passed on, and the scan says so.  The purge walks this,
   --  not the pages: what is kept is what is here, shown or not.
   procedure Scan_Entries
     (Target  : State_Target;
      Process : not null access procedure
        (Metadata : Entry_Metadata; Created_At : String);
      Status  : out Read_Status);

   procedure Read_Pending
     (Target : State_Target;
      Value  : out Stabbypossum_JSON.Value;
      Status : out Read_Status);

   procedure Write_Pending
     (Target : State_Target;
      Value  : Stabbypossum_JSON.Value;
      Status : out Write_Status);

   procedure Clear_Pending
     (Target : State_Target;
      Status : out Write_Status);

   type Activation_Status is
     (State_Active,
      State_Not_Active,
      State_Activation_Invalid,
      State_Activation_IO_Error);

   procedure Activation
     (Target : State_Target;
      Status : out Activation_Status);

   procedure Activate
     (Target : State_Target;
      Status : out Write_Status);

private
   type State_Target is record
      Storage_Root : Ada.Strings.Unbounded.Unbounded_String;
      Timeline     : Timeline_Kind :=
        Stabbypossum_Local_Delivery_Helpers.Federated_Timeline;
      Owner        : Ada.Strings.Unbounded.Unbounded_String;
      Valid        : Boolean := False;
   end record;
end Stabbypossum_Local_Delivery_State;
