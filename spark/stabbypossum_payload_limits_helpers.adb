package body Stabbypossum_Payload_Limits_Helpers
  with SPARK_Mode
is
   function Maximum_Bytes (Class : Payload_Class) return Positive is
   begin
      return
        (case Class is
           when ActivityPub_Message => Max_ActivityPub_Message_Bytes,
           when Durable_Spool_Control => Max_Durable_Spool_Control_Bytes,
           when Notification_Record => Max_Notification_Record_Bytes);
   end Maximum_Bytes;

   function Within_Limit
     (Class      : Payload_Class;
      Byte_Count : Natural) return Boolean
   is
   begin
      return Byte_Count <= Maximum_Bytes (Class);
   end Within_Limit;
end Stabbypossum_Payload_Limits_Helpers;
