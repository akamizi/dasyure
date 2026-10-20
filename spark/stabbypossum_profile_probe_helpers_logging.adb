with Stabbypossum_Log;
with Stabbypossum_Profile_Probe_Helpers;

package body Stabbypossum_Profile_Probe_Helpers_Logging
  with SPARK_Mode => Off
is
   use type Stabbypossum_Profile_Probe_Helpers.Profile_Probe_Decision;

   function Classify_Public_Search_Response_With_Log
     (Status        : Integer;
      Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return
        Stabbypossum_Profile_Probe_Helpers.Profile_Probe_Decision
   is
      Result : constant Stabbypossum_Profile_Probe_Helpers.Profile_Probe_Decision :=
        Stabbypossum_Profile_Probe_Helpers.Classify_Public_Search_Response
          (Status        => Status,
           Payload       => Payload,
           Actor_URL     => Actor_URL,
           Account_Query => Account_Query);
   begin
      if Result = Stabbypossum_Profile_Probe_Helpers.Profile_Probe_Invalid_Input then
         Stabbypossum_Log.Debug_XULF
           (Context => "profile-probe",
            Event   => "classify-public-search-response",
            Reason  => "invalid-account-query",
            File    => "spark/stabbypossum_profile_probe_helpers.adb",
            Line    => 124,
            Site    => "1a2bcf17-ff89-4a0d-a3f3-9f7fb8f2b4c4",
            Extra   =>
              Stabbypossum_Log.Field ("status", Status)
              & Stabbypossum_Log.Field ("payload-length", Payload'Length)
              & Stabbypossum_Log.Field
                ("payload-empty", Boolean'Image (Payload'Length = 0))
              & Stabbypossum_Log.Field ("actor-url-length", Actor_URL'Length)
              & Stabbypossum_Log.Field
                ("actor-url-empty", Boolean'Image (Actor_URL'Length = 0))
              & Stabbypossum_Log.Field
                ("account-query-length", Account_Query'Length)
              & Stabbypossum_Log.Field
                ("account-query-first-char",
                 (if Account_Query'Length > 0
                  then String'(1 => Account_Query (Account_Query'First))
                  else "n/a"))
              & Stabbypossum_Log.Field
                ("account-query-safe",
                 Boolean'Image (Stabbypossum_Profile_Probe_Helpers.Is_Safe_Account_Query
                                   (Account_Query)))
              & Stabbypossum_Log.Field
                ("query-has-at-prefix",
                 Boolean'Image (Account_Query'Length > 0
                                and then Account_Query (Account_Query'First) = '@'))
              & Stabbypossum_Log.Field
                ("decision",
                 Stabbypossum_Profile_Probe_Helpers.Profile_Probe_Decision'Image (Result)),
            Required_Fields =>
              "status,payload-length,payload-empty,actor-url-length,actor-url-empty,account-query-length,account-query-first-char,account-query-safe,query-has-at-prefix,decision");
      end if;

      return Result;
   end Classify_Public_Search_Response_With_Log;
end Stabbypossum_Profile_Probe_Helpers_Logging;
