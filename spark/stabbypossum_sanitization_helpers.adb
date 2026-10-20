package body Stabbypossum_Sanitization_Helpers
  with SPARK_Mode
is
   function Limit_Value (Limit : Sanitization_Limit) return Positive is
   begin
      case Limit is
         when Raw_Body_Limit          => return Max_ActivityPub_Raw_Body_Bytes;
         when Durable_Control_Limit    => return Max_Durable_Control_Bytes;
         when JSON_Depth_Limit         => return Max_JSON_Depth;
         when JSON_Node_Limit          => return Max_JSON_Nodes;
         when Object_Member_Limit      => return Max_Object_Members;
         when Array_Element_Limit      => return Max_Array_Elements;
         when Member_Name_Limit        => return Max_Member_Name_Bytes;
         when String_Value_Limit       => return Max_String_Value_Bytes;
         when Acquired_Base64_Limit    => return Max_Acquired_Base64_Bytes;
         when Absolute_URI_Limit       => return Max_Absolute_URI_Bytes;
         when Local_UID_Limit          => return Max_Local_UID_Bytes;
         when Verified_Key_ID_Limit    => return Max_Verified_Key_ID_Bytes;
         when Audience_Entry_Limit     => return Max_Audience_Entries;
         when Tag_Entry_Limit          => return Max_Tag_Entries;
         when Attachment_Entry_Limit   => return Max_Attachment_Entries;
         when Quarantine_Reason_Limit  => return Max_Quarantine_Reason_Bytes;
      end case;
   end Limit_Value;

   function Within_Limit
     (Value : Natural;
      Limit : Sanitization_Limit) return Boolean
   is
   begin
      return Value <= Limit_Value (Limit);
   end Within_Limit;

   function Last_Result_Name (Result : Last_Result) return String is
   begin
      case Result is
         when Result_None => return "none";
         when Invalid_Control_Name => return "invalid-control-name";
         when Invalid_Envelope => return "invalid-envelope";
         when Invalid_State_Envelope => return "invalid-state-envelope";
         when Invalid_Base64 => return "invalid-base64";
         when Raw_Hash_Mismatch => return "raw-hash-mismatch";
         when Invalid_UTF8 => return "invalid-utf8";
         when Invalid_JSON => return "invalid-json";
         when Duplicate_JSON_Key => return "duplicate-json-key";
         when JSON_Depth_Exceeded => return "json-depth-limit";
         when JSON_Node_Exceeded => return "json-node-limit";
         when JSON_Member_Exceeded => return "json-member-limit";
         when JSON_Array_Exceeded => return "json-array-limit";
         when JSON_Name_Exceeded => return "json-name-limit";
         when JSON_String_Exceeded => return "json-string-limit";
         when Invalid_Source => return "invalid-source";
         when Invalid_Auth_Context => return "invalid-auth-context";
         when Scope_Kind_Mismatch => return "scope-kind-mismatch";
         when Missing_Required_Field => return "missing-required-field";
         when Wrong_Field_Type => return "wrong-field-type";
         when Forbidden_Field => return "forbidden-field";
         when Invalid_URI => return "invalid-uri";
         when Invalid_Host => return "invalid-host";
         when Invalid_Activity => return "invalid-activity";
         when Control_Too_Large => return "control-too-large";
         when Sanitization_Attempts_Exhausted =>
            return "sanitization-attempts-exhausted";
         when Business_Transient => return "business-transient";
         when Business_Permanent => return "business-permanent";
         when Business_Invalid => return "business-invalid";
         when Business_Exhausted => return "business-exhausted";
      end case;
   end Last_Result_Name;

   function Parse_Last_Result (Name : String) return Last_Result is
   begin
      for Result in Last_Result loop
         if Name = Last_Result_Name (Result) then
            return Result;
         end if;
      end loop;
      return Invalid_Envelope;
   end Parse_Last_Result;

   function Valid_Last_Result_Name (Name : String) return Boolean is
   begin
      for Result in Last_Result loop
         if Name = Last_Result_Name (Result) then
            return True;
         end if;
      end loop;
      return False;
   end Valid_Last_Result_Name;

   function Is_Sanitization_Failure (Result : Last_Result) return Boolean is
   begin
      return Result in Invalid_Control_Name .. Sanitization_Attempts_Exhausted;
   end Is_Sanitization_Failure;

   function Decide_Admission
     (Global_Files       : Natural;
      Global_Bytes       : Natural;
      Authority_Files    : Natural;
      Authority_Bytes    : Natural;
      New_Control_Bytes  : Natural) return Admission_Status
   is
   begin
      if New_Control_Bytes = 0
        or else New_Control_Bytes > Max_Durable_Control_Bytes
      then
         return Admission_Invalid_Control_Size;
      elsif Global_Files >= Max_Global_Acquired_Files
        or else Global_Bytes > Max_Global_Acquired_Bytes
        or else
          New_Control_Bytes > Max_Global_Acquired_Bytes - Global_Bytes
      then
         return Admission_Global_Full;
      elsif Authority_Files >= Max_Authority_Acquired_Files
        or else Authority_Bytes > Max_Authority_Acquired_Bytes
        or else
          New_Control_Bytes > Max_Authority_Acquired_Bytes - Authority_Bytes
      then
         return Admission_Source_Full;
      else
         return Admission_Accepted;
      end if;
   end Decide_Admission;

   function Admission_Authority (Verified_Key_ID : String) return String is
      V : constant String (1 .. Verified_Key_ID'Length) := Verified_Key_ID;
      HTTPS : Boolean := False;
      Start : Natural := 0;
      Stop  : Natural := 0;
   begin
      if V'Length >= 8 and then V (1 .. 8) = "https://" then
         HTTPS := True;
         Start := 9;
      elsif V'Length >= 7 and then V (1 .. 7) = "http://" then
         Start := 8;
      else
         return "";
      end if;
      if Start > V'Last then
         return "";
      end if;
      Stop := V'Last;
      for Index in Start .. V'Last loop
         if V (Index) in '/' | '?' | '#' then
            Stop := Index - 1;
            exit;
         end if;
      end loop;
      if Stop < Start then
         return "";
      end if;

      declare
         Raw : constant String := V (Start .. Stop);
         Port_Start : Natural := 0;
         Host_Last : Natural := Raw'Last;
      begin
         if not Stabbypossum_Spool_Envelope_Helpers.Valid_Request_Host (Raw) then
            return "";
         end if;
         if Raw (Raw'First) = '[' then
            for Index in Raw'First + 1 .. Raw'Last loop
               if Raw (Index) = ']' then
                  Host_Last := Index;
                  if Index < Raw'Last then
                     Port_Start := Index + 2;
                  end if;
                  exit;
               end if;
            end loop;
         else
            for Index in Raw'Range loop
               if Raw (Index) = ':' then
                  Host_Last := Index - 1;
                  Port_Start := Index + 1;
                  exit;
               end if;
            end loop;
         end if;

         declare
            Host : String (1 .. 253) := (others => ' ');
            Host_Length : constant Natural := Host_Last - Raw'First + 1;
         begin
            for Index in 1 .. Host_Length loop
               declare
                  Ch : constant Character := Raw (Raw'First + Index - 1);
               begin
                  Host (Index) :=
                    (if Ch in 'A' .. 'Z'
                     then Character'Val
                       (Character'Pos (Ch) - Character'Pos ('A')
                        + Character'Pos ('a'))
                     else Ch);
               end;
            end loop;
            if Port_Start /= 0 then
               declare
                  First_Digit : Natural := Port_Start;
               begin
                  --  Valid_Request_Host already checks the numeric port.
                  --  Canonicalization only removes leading zeroes; it need
                  --  not parse the same integer and format it a second time.
                  if First_Digit not in Raw'Range then
                     return "";
                  end if;
                  while First_Digit < Raw'Last
                    and then Raw (First_Digit) = '0'
                  loop
                     pragma Loop_Invariant (First_Digit in Raw'Range);
                     First_Digit := First_Digit + 1;
                  end loop;
                  if Raw'Last - First_Digit + 1 > 5 then
                     return "";
                  end if;
                  return Host (1 .. Host_Length) & ":"
                    & Raw (First_Digit .. Raw'Last);
               end;
            elsif HTTPS then
               return Host (1 .. Host_Length) & ":443";
            else
               return Host (1 .. Host_Length) & ":80";
            end if;
         end;
      end;
   end Admission_Authority;

   function Next_Sanitization_Attempt
     (Current : Natural) return Sanitization_Attempt
   is
   begin
      if Current >= Max_Sanitization_Attempts then
         return (Valid => False, Value => Current);
      end if;
      return (Valid => True, Value => Current + 1);
   end Next_Sanitization_Attempt;

   function Charges_Raw_Admission
     (Form  : Stabbypossum_Spool_Envelope_Helpers.Envelope_Form;
      State : Stabbypossum_Spool_Helpers.V2_Spool_State) return Boolean
   is
      use Stabbypossum_Spool_Envelope_Helpers;
      use Stabbypossum_Spool_Helpers;
   begin
      return Form = Acquired_Form
        and then State in V2_Ingress | V2_Terminal;
   end Charges_Raw_Admission;
end Stabbypossum_Sanitization_Helpers;
