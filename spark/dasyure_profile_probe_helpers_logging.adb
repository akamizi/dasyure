with Dasyure_Log;
with Dasyure_Profile_Probe_Helpers;

package body Dasyure_Profile_Probe_Helpers_Logging
  with SPARK_Mode => Off
is
   use type Dasyure_Profile_Probe_Helpers.Profile_Probe_Decision;

   function Classify_Public_Search_Response_With_Log
     (Status        : Integer;
      Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return
        Dasyure_Profile_Probe_Helpers.Profile_Probe_Decision
   is
      Result : constant Dasyure_Profile_Probe_Helpers.Profile_Probe_Decision :=
        Dasyure_Profile_Probe_Helpers.Classify_Public_Search_Response
          (Status        => Status,
           Payload       => Payload,
           Actor_URL     => Actor_URL,
           Account_Query => Account_Query);
   begin
      if Result = Dasyure_Profile_Probe_Helpers.Profile_Probe_Invalid_Input then
         Dasyure_Log.Debug_XULF
           (Context => "profile-probe",
            Event   => "classify-public-search-response",
            Reason  => "invalid-account-query",
            File    => "spark/dasyure_profile_probe_helpers.adb",
            Line    => 124,
            Site    => "1a2bcf17-ff89-4a0d-a3f3-9f7fb8f2b4c4",
            Extra   =>
              Dasyure_Log.Field ("status", Status)
              & Dasyure_Log.Field ("payload-length", Payload'Length)
              & Dasyure_Log.Field
                ("payload-empty", Boolean'Image (Payload'Length = 0))
              & Dasyure_Log.Field ("actor-url-length", Actor_URL'Length)
              & Dasyure_Log.Field
                ("actor-url-empty", Boolean'Image (Actor_URL'Length = 0))
              & Dasyure_Log.Field
                ("account-query-length", Account_Query'Length)
              & Dasyure_Log.Field
                ("account-query-first-char",
                 (if Account_Query'Length > 0
                  then String'(1 => Account_Query (Account_Query'First))
                  else "n/a"))
              & Dasyure_Log.Field
                ("account-query-safe",
                 Boolean'Image (Dasyure_Profile_Probe_Helpers.Is_Safe_Account_Query
                                   (Account_Query)))
              & Dasyure_Log.Field
                ("query-has-at-prefix",
                 Boolean'Image (Account_Query'Length > 0
                                and then Account_Query (Account_Query'First) = '@'))
              & Dasyure_Log.Field
                ("decision",
                 Dasyure_Profile_Probe_Helpers.Profile_Probe_Decision'Image (Result)),
            Required_Fields =>
              "status,payload-length,payload-empty,actor-url-length,actor-url-empty,account-query-length,account-query-first-char,account-query-safe,query-has-at-prefix,decision");
      end if;

      return Result;
   end Classify_Public_Search_Response_With_Log;
end Dasyure_Profile_Probe_Helpers_Logging;
