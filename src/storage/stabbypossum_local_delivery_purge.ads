with Ada.Calendar;
with Ada.Strings.Unbounded;

with Stabbypossum_Local_Delivery;

package Stabbypossum_Local_Delivery_Purge is
   type Reference_Status is
     (Reference_Found, Reference_Absent, Reference_Indeterminate);

   --  O(1) membership probe through the recovered local-delivery journal.
   --  Operational/corrupt states are deliberately not collapsed to absent.
   procedure Probe_Object
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID : String;
      Status    : out Reference_Status);

   type Membership_Age_Status is
     (Membership_Fresh, Membership_Expired, Membership_Absent,
      Membership_Age_Indeterminate);

   --  Retention belongs to the local-delivery membership, not to the cached
   --  remote object's mtime.  A years-old remote post received today is a
   --  fresh Home entry.  Corrupt/unrecovered journals remain indeterminate.
   procedure Probe_Membership_Age
     (Target    : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID : String;
      Cutoff    : Ada.Calendar.Time;
      Status    : out Membership_Age_Status);

   type Delete_Preparation_Status is
     (Delete_Ready, Delete_Not_Found, Delete_Indeterminate,
      Delete_Order_Exhausted);

   procedure Prepare_Delete
     (Target       : Stabbypossum_Local_Delivery.Delivery_Target;
      Object_ID    : String;
      Entry_Key    : out Ada.Strings.Unbounded.Unbounded_String;
      Mutation_Key : out Ada.Strings.Unbounded.Unbounded_String;
      Status       : out Delete_Preparation_Status;
      Entry_ID     : String := "");
   --  Entry_ID, when given, picks the one entry of Object_ID: several
   --  notifications can be about the same post.
end Stabbypossum_Local_Delivery_Purge;
