with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

with GNAT.MD5;

with Dasyure_Durable_Spool.V2;
with Dasyure_JSON;
with Dasyure_Local_Delivery;
with Dasyure_Local_Delivery_Helpers;
with Dasyure_Queue_Publisher;

package body Dasyure_Local_Purge_Publisher is
   use Ada.Strings.Unbounded;

   function MD5_Hex (Value : String) return String is
   begin
      return GNAT.MD5.Digest (Value);
   end MD5_Hex;

   function Is_Config_Local_ID
     (Config : Dasyure_Server_Config.Server_Config;
      ID     : String) return Boolean
   is
      Base : constant String := To_String (Config.Baseurl);
   begin
      return Base /= ""
        and then ID'Length > Base'Length
        and then ID (ID'First .. ID'First + Base'Length - 1) = Base
        and then ID (ID'First + Base'Length) = '/';
   exception
      when others =>
         return False;
   end Is_Config_Local_ID;

   function Candidate_Order_Key return String is
      Raw : constant String :=
        Ada.Strings.Fixed.Trim
          (Long_Long_Integer'Image
             (Long_Long_Integer
                (Dasyure_Durable_Spool.V2.Current_Unix_Microseconds)),
           Ada.Strings.Both);
   begin
      return Raw & "-000";
   end Candidate_Order_Key;

   function Publish_Purge_Delete
     (Config   : Dasyure_Server_Config.Server_Config;
      UID      : String;
      Timeline : Dasyure_Local_Delivery.Timeline_Kind;
      ID       : String;
      Entry_ID : String := "") return Boolean
   is
      use type Dasyure_Local_Delivery.Timeline_Kind;
      --  ID is the object.  The entry is the same unless the stored
      --  entry says otherwise (a notification: the activity).
      Entry_Name : constant String := (if Entry_ID = "" then ID else Entry_ID);
      Candidate : constant String := Candidate_Order_Key;
      Empty_Projection : constant Dasyure_JSON.Value :=
        Dasyure_JSON.Create_Object;
   begin
      if ID = "" or else Entry_Name = "" then
         return True;
      end if;
      return Dasyure_Queue_Publisher.Publish_Local_Delivery
        (Base            => To_String (Config.Basedir),
         UID             => UID,
         Parent_Job_ID   =>
           "purge:" & Dasyure_Local_Delivery_Helpers.Timeline_Name (Timeline)
           & ":" & UID & ":" & MD5_Hex (Entry_Name) & ":" & Candidate,
         Timeline        => Timeline,
         Operation       => Dasyure_Local_Delivery.Delete_Operation,
         Entry_Key       => Candidate,
         Mutation_Key    => Candidate,
         Entry_ID        => Entry_Name,
         Object_ID       => ID,
         Revision        => "",
         Projection_Type =>
           (if Timeline = Dasyure_Local_Delivery.Notifications_Timeline
            then Dasyure_Local_Delivery.Notification_Projection
            else Dasyure_Local_Delivery.Status_Projection),
         Projection      => Empty_Projection,
         Resolution      => Dasyure_Local_Delivery.Existing_Resolution);
   exception
      when others =>
         return False;
   end Publish_Purge_Delete;
end Dasyure_Local_Purge_Publisher;
