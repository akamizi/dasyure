package Stabbypossum_Session_Helpers
  with SPARK_Mode
is
   pragma Pure;

   -- Pure decision layer for stabbypossum_auth.adb's UI session cookie/token
   -- lifecycle (login, expiry check, logout). The actual token value and the
   -- filesystem record it names are impure (random generation, disk I/O) and
   -- stay in the adapter; only the cookie-string formatting and the
   -- expiry/age decision are proved here.

   Max_Session_Age_Seconds : constant Long_Long_Integer := 604_800;

   function Session_Expired
     (Created_Unix_Seconds : Long_Long_Integer;
      Now_Unix_Seconds     : Long_Long_Integer) return Boolean
     with
       Global => null,
       Pre =>
         Created_Unix_Seconds in 0 .. 10_000_000_000_000
         and then Now_Unix_Seconds in 0 .. 10_000_000_000_000,
       Post =>
         Session_Expired'Result =
           (Now_Unix_Seconds < Created_Unix_Seconds
            or else Now_Unix_Seconds - Created_Unix_Seconds
                      > Max_Session_Age_Seconds);

   function Set_Cookie_Header
     (Cookie_Name    : String;
      Token          : String;
      Secure         : Boolean;
      Max_Age_Seconds : Long_Long_Integer := Max_Session_Age_Seconds)
      return String
     with
       Global => null,
       Pre =>
         Cookie_Name'First = 1
         and then Cookie_Name'Length <= 64
         and then Token'First = 1
         and then Token'Length <= 128
         and then Max_Age_Seconds in 1 .. Max_Session_Age_Seconds;

   function Clear_Cookie_Header
     (Cookie_Name : String;
      Secure      : Boolean) return String
     with
       Global => null,
       Pre => Cookie_Name'First = 1 and then Cookie_Name'Length <= 64;

end Stabbypossum_Session_Helpers;
