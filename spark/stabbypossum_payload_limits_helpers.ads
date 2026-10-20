package Stabbypossum_Payload_Limits_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Payload_Class is
     (ActivityPub_Message,
      Durable_Spool_Control,
      Notification_Record);

   Max_ActivityPub_Message_Bytes : constant Positive := 262_144;
   Max_Durable_Spool_Control_Bytes : constant Positive := 524_288;
   Max_Notification_Record_Bytes : constant Positive := 100_000;

   function Maximum_Bytes (Class : Payload_Class) return Positive
   with
     Global => null,
     Post =>
       Maximum_Bytes'Result =
         (case Class is
            when ActivityPub_Message => Max_ActivityPub_Message_Bytes,
            when Durable_Spool_Control => Max_Durable_Spool_Control_Bytes,
            when Notification_Record => Max_Notification_Record_Bytes);

   function Within_Limit
     (Class      : Payload_Class;
      Byte_Count : Natural) return Boolean
   with
     Global => null,
     Post =>
       Within_Limit'Result = (Byte_Count <= Maximum_Bytes (Class));
end Stabbypossum_Payload_Limits_Helpers;
