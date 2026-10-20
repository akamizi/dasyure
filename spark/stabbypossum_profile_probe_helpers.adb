package body Stabbypossum_Profile_Probe_Helpers
  with SPARK_Mode
is
   Search_Path : constant String := "/api/v2/search?type=accounts&q=";

   function Is_Account_Query_Character (Ch : Character) return Boolean is
   begin
      return Ch in 'A' .. 'Z'
        or else Ch in 'a' .. 'z'
        or else Ch in '0' .. '9'
        or else Ch = '@'
        or else Ch = '.'
        or else Ch = '-'
        or else Ch = '_';
   end Is_Account_Query_Character;

   function Is_Safe_Account_Query (Value : String) return Boolean is
   begin
      if Value'Length < 3 or else Value'Length > Max_Account_Query_Length then
         return False;
      end if;

      if Value (Value'First) /= '@' then
         return False;
      end if;

      for Index in Value'Range loop
         if not Is_Account_Query_Character (Value (Index)) then
            return False;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Is_Account_Query_Character (Value (Seen)));
      end loop;

      return True;
   end Is_Safe_Account_Query;

   function Mastodon_Public_Account_Search_URL
     (Remote_Origin : String;
      Account_Query : String) return String
   is
      Remote_Origin_Length : constant Natural := Remote_Origin'Length;
      Search_Path_Length   : constant Natural := Search_Path'Length;
      Account_Query_Length : constant Natural := Account_Query'Length;
      URL_Length           : constant Natural :=
        Remote_Origin_Length + Search_Path_Length + Account_Query_Length;
      Result_URL : String (1 .. URL_Length) := (others => ' ');
   begin
      pragma Assert (URL_Length <= Max_Search_URL_Length);

      Result_URL (1 .. Remote_Origin_Length) := Remote_Origin;
      Result_URL (Remote_Origin_Length + 1 ..
                  Remote_Origin_Length + Search_Path_Length) := Search_Path;
      Result_URL (Remote_Origin_Length + Search_Path_Length + 1 .. URL_Length)
        := Account_Query;

      return Result_URL;
   end Mastodon_Public_Account_Search_URL;

   function Payload_Matches_Profile
     (Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return Boolean
   is
   begin
      if not Is_Safe_Account_Query (Account_Query) then
         return False;
      end if;

      if Actor_URL'Length > 0
         and then Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
           (Payload, Actor_URL)
      then
         return True;
      end if;

      if Account_Query (Account_Query'First) = '@' then
         return
           Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
             (Payload,
              Account_Query (Account_Query'First + 1 .. Account_Query'Last));
      end if;

      return
        Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
          (Payload,
           Account_Query);
   end Payload_Matches_Profile;

   function Classify_Public_Search_Response
     (Status        : Integer;
      Payload       : String;
      Actor_URL     : String;
      Account_Query : String) return Profile_Probe_Decision
   is
   begin
      if not Is_Safe_Account_Query (Account_Query) then
         return Profile_Probe_Invalid_Input;
      end if;

      if Status = 200 then
         if Payload_Matches_Profile (Payload, Actor_URL, Account_Query) then
            return Profile_Probe_Profile_Found;
         end if;

         return Profile_Probe_Not_In_Public_Cache;
      elsif Status = 401 then
         return Profile_Probe_Auth_Required;
      elsif Status = 403 then
         return Profile_Probe_Forbidden;
      elsif Status = 404 or else Status = 405 or else Status = 410 then
         return Profile_Probe_Unsupported;
      elsif Status = 0 or else Status >= 500 then
         return Profile_Probe_Remote_Error;
      end if;

      return Profile_Probe_Inconclusive;
   end Classify_Public_Search_Response;
end Stabbypossum_Profile_Probe_Helpers;
