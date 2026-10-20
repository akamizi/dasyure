package Stabbypossum_PEM_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_PEM_Length : constant Natural := 8_192;

   Public_Key_Header : constant String := "-----BEGIN PUBLIC KEY-----";
   Public_Key_Footer : constant String := "-----END PUBLIC KEY-----";
   Private_Key_Header : constant String := "-----BEGIN PRIVATE KEY-----";
   Private_Key_Footer : constant String := "-----END PRIVATE KEY-----";

   type PEM_Check_Status is
     (PEM_OK,
      PEM_Too_Long,
      PEM_Missing_Header,
      PEM_Missing_Footer,
      PEM_Bad_Body);

   type PEM_Check_Result is record
      Status : PEM_Check_Status;
   end record;

   function PEM_Accepted (Result : PEM_Check_Result) return Boolean
     with
       Global => null,
       Post => PEM_Accepted'Result = (Result.Status = PEM_OK);

   function Is_Base64_Character (Ch : Character) return Boolean
     with
       Global => null,
       Post =>
         Is_Base64_Character'Result =
           (Ch in 'A' .. 'Z'
            or else Ch in 'a' .. 'z'
            or else Ch in '0' .. '9'
            or else Ch = '+'
            or else Ch = '/'
            or else Ch = '=');

   function Public_Key_PEM_Status (Value : String) return PEM_Check_Result
     with
       Global => null;

   function Private_Key_PEM_Status (Value : String) return PEM_Check_Result
     with
       Global => null;
end Stabbypossum_PEM_Helpers;
