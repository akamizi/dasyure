with Stabbypossum_HTTP_Out_Helpers;
with Stabbypossum_String_Helpers;

package Stabbypossum_Profile_Probe_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Account_Query_Length : constant Natural := 256;
   Max_Search_URL_Length    : constant Natural := 4096;

   type Profile_Probe_Decision is
     (Profile_Probe_Invalid_Input,
      Profile_Probe_Profile_Found,
      Profile_Probe_Not_In_Public_Cache,
      Profile_Probe_Auth_Required,
      Profile_Probe_Forbidden,
      Profile_Probe_Unsupported,
      Profile_Probe_Remote_Error,
      Profile_Probe_Inconclusive);

   function Is_Account_Query_Character (Ch : Character) return Boolean
     with Global => null;

   function Is_Safe_Account_Query (Value : String) return Boolean
     with
       Global => null,
       Post =>
         (if Is_Safe_Account_Query'Result then
            Value'Length in 3 .. Max_Account_Query_Length
            and then Value (Value'First) = '@'
            and then
              (for all Index in Value'Range =>
                 Is_Account_Query_Character (Value (Index))));

   function Mastodon_Public_Account_Search_URL
     (Remote_Origin : String;
      Account_Query : String) return String
     with
       Global => null,
       Pre =>
         Stabbypossum_HTTP_Out_Helpers.Is_Safe_Remote_URL (Remote_Origin)
         and then Is_Safe_Account_Query (Account_Query)
         and then Remote_Origin'Length + Account_Query'Length + 31
           <= Max_Search_URL_Length,
       Post =>
         Mastodon_Public_Account_Search_URL'Result'Length
           = Remote_Origin'Length + Account_Query'Length + 31
         and then Stabbypossum_String_Helpers.Starts_With
           (Mastodon_Public_Account_Search_URL'Result, Remote_Origin);

   function Payload_Matches_Profile
     (Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return Boolean
     with Global => null;

   function Classify_Public_Search_Response
     (Status        : Integer;
      Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return Profile_Probe_Decision
     with Global => null;
end Stabbypossum_Profile_Probe_Helpers;
