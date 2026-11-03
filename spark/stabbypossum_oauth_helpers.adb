with Stabbypossum_Password_Hash_Helpers;

package body Stabbypossum_OAuth_Helpers
  with SPARK_Mode
is
   function Is_Trim_Character (Value : Character) return Boolean is
     (Value = ' '
      or else Value = Character'Val (9)
      or else Value = Character'Val (10)
      or else Value = Character'Val (13));

   function Lower_ASCII (Value : Character) return Character is
     (if Value in 'A' .. 'Z'
      then Character'Val
        (Character'Pos (Value) - Character'Pos ('A') + Character'Pos ('a'))
      else Value);

   function Same_Lowercase_Slice
     (Left        : String;
      Left_First  : Natural;
      Left_Last   : Natural;
      Right       : String;
      Right_First : Natural;
      Right_Last  : Natural) return Boolean
     with
       Pre =>
         ((Left_First = 0 and then Left_Last = 0)
          or else (Left_First in Left'Range
                   and then Left_Last in Left'Range
                   and then Left_First <= Left_Last))
         and then
         ((Right_First = 0 and then Right_Last = 0)
          or else (Right_First in Right'Range
                   and then Right_Last in Right'Range
                   and then Right_First <= Right_Last))
   is
      Left_Index  : Natural := Left_First;
      Right_Index : Natural := Right_First;
   begin
      if Left_First = 0 or else Right_First = 0 then
         return Left_First = Right_First;
      end if;

      if Left_Last - Left_First /= Right_Last - Right_First then
         return False;
      end if;

      while Left_Index <= Left_Last loop
         if Lower_ASCII (Left (Left_Index))
           /= Lower_ASCII (Right (Right_Index))
         then
            return False;
         end if;

         pragma Loop_Invariant (Left_Index in Left_First .. Left_Last);
         pragma Loop_Invariant (Right_Index in Right_First .. Right_Last);
         pragma Loop_Invariant
           (Left_Index - Left_First = Right_Index - Right_First);

         exit when Left_Index = Left_Last;
         Left_Index := Left_Index + 1;
         Right_Index := Right_Index + 1;
      end loop;

      return True;
   end Same_Lowercase_Slice;

   procedure Trim_Bounds
     (Value : String;
      First : out Natural;
      Last  : out Natural)
     with
       Post =>
         (First = 0 and then Last = 0)
         or else (First in Value'Range
                  and then Last in Value'Range
                  and then First <= Last)
   is
   begin
      First := 0;
      Last := 0;

      for Index in Value'Range loop
         if not Is_Trim_Character (Value (Index)) then
            First := Index;
            exit;
         end if;

         pragma Loop_Invariant
           (First = 0 or else First in Value'Range);
      end loop;

      if First = 0 then
         return;
      end if;

      Last := First;

      for Index in First .. Value'Last loop
         if not Is_Trim_Character (Value (Index)) then
            Last := Index;
         end if;

         pragma Loop_Invariant (First in Value'Range);
         pragma Loop_Invariant (Last in First .. Index);
      end loop;
   end Trim_Bounds;

   function OAuth_Authorize_Arguments_OK
     (Client_ID     : String;
      Redirect_URI  : String;
      Response_Type : String) return Boolean
   is
   begin
      return Stabbypossum_String_Helpers.Is_Present (Client_ID)
        and then Stabbypossum_String_Helpers.Is_Present (Redirect_URI)
        and then Response_Type = "code";
   end OAuth_Authorize_Arguments_OK;

   function OAuth_Login_Arguments_OK
     (Login        : String;
      Password     : String;
      Redirect_URI : String;
      Client_ID    : String) return Boolean
   is
   begin
      return Stabbypossum_String_Helpers.Is_Present (Login)
        and then Stabbypossum_String_Helpers.Is_Present (Password)
        and then Stabbypossum_String_Helpers.Is_Present (Redirect_URI)
        and then Stabbypossum_String_Helpers.Is_Present (Client_ID);
   end OAuth_Login_Arguments_OK;

   function OAuth_Basic_Login_Arguments_OK
     (Login    : String;
      Password : String) return Boolean
   is
   begin
      return Stabbypossum_String_Helpers.Is_Present (Login)
        and then Stabbypossum_String_Helpers.Is_Present (Password);
   end OAuth_Basic_Login_Arguments_OK;

   function OAuth_Canonical_Login (Value, Host : String) return String is
      First      : Natural;
      Last       : Natural;
      Host_First : Natural;
      Host_Last  : Natural;
      Start      : Natural;
      At_Pos     : Natural := 0;
   begin
      Trim_Bounds (Value, First, Last);
      Trim_Bounds (Host, Host_First, Host_Last);

      if First = 0 then
         return "";
      end if;

      Start := First;
      if Value (First) = '@' then
         if First = Last then
            return "";
         end if;

         Start := First + 1;
      end if;

      if Start > Last then
         return "";
      end if;

      for Index in Start .. Last loop
         if Value (Index) = '@' then
            At_Pos := Index;
            exit;
         end if;

         pragma Loop_Invariant
           (for all Seen in Start .. Index =>
              Value (Seen) /= '@');
      end loop;

      if At_Pos = 0 then
         return Value (Start .. Last);
      end if;

      if At_Pos = Start or else At_Pos = Last then
         return Value (Start .. Last);
      end if;

      if Same_Lowercase_Slice
        (Value, At_Pos + 1, Last, Host, Host_First, Host_Last)
      then
         return Value (Start .. At_Pos - 1);
      end if;

      return Value (Start .. Last);
   end OAuth_Canonical_Login;

   function OAuth_Token_Arguments_OK
     (Grant_Type    : String;
      Code          : String;
      Client_ID     : String;
      Client_Secret : String;
      Redirect_URI  : String) return Boolean
   is
   begin
      return Stabbypossum_String_Helpers.Is_Present (Grant_Type)
        and then Stabbypossum_String_Helpers.Is_Present (Code)
        and then Stabbypossum_String_Helpers.Is_Present (Client_ID)
        and then Stabbypossum_String_Helpers.Is_Present (Client_Secret)
        and then Stabbypossum_String_Helpers.Is_Present (Redirect_URI);
   end OAuth_Token_Arguments_OK;

   function Redirect_URI_Matches
     (Registered, Requested : String) return Boolean is
   begin
      return Registered /= "" and then Registered = Requested;
   end Redirect_URI_Matches;

   function Authorization_Code_Valid
     (Stored_Code, Submitted_Code : String) return Boolean is
   begin
      if Stored_Code = "" then
         return False;

      -- A submitted code longer than Constant_Time_Equal's bound can
      -- never equal an internally-generated stored code; reject it
      -- with plain equality (still False) rather than risk violating
      -- the helper's length precondition on attacker-controlled input.
      elsif Stored_Code'Length
        > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
        or else Submitted_Code'Length
          > Stabbypossum_Password_Hash_Helpers.Max_Part_Length
      then
         return Stored_Code = Submitted_Code;
      else
         return Stabbypossum_Password_Hash_Helpers.Constant_Time_Equal
           (Stored_Code, Submitted_Code);
      end if;
   end Authorization_Code_Valid;

   function OAuth_Revoke_Arguments_OK
     (Token_ID      : String;
      Client_ID     : String;
      Client_Secret : String) return Boolean
   is
   begin
      return Stabbypossum_String_Helpers.Is_Present (Token_ID)
        and then Stabbypossum_String_Helpers.Is_Present (Client_ID)
        and then Stabbypossum_String_Helpers.Is_Present (Client_Secret);
   end OAuth_Revoke_Arguments_OK;

   function OAuth_Is_OOB_Redirect (Redirect_URI : String) return Boolean is
   begin
      return Redirect_URI = "urn:ietf:wg:oauth:2.0:oob";
   end OAuth_Is_OOB_Redirect;

   function Contains_Character
     (Value  : String;
      Needle : Character) return Boolean
   is
   begin
      for Index in Value'Range loop
         if Value (Index) = Needle then
            return True;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              Value (Seen) /= Needle);
      end loop;

      return False;
   end Contains_Character;

   function OAuth_Redirect_Code_Separator
     (Redirect_URI : String) return Character
   is
   begin
      if Contains_Character (Redirect_URI, '?') then
         return '&';
      end if;

      return '?';
   end OAuth_Redirect_Code_Separator;

   function OAuth_Redirect_Form_Source (Redirect_URI : String) return String
   is
      Colon : Natural := 0;
      Last  : Natural;
   begin
      for Index in Redirect_URI'Range loop
         if Redirect_URI (Index) = ':' then
            Colon := Index;
            exit;
         end if;
      end loop;

      if Colon <= Redirect_URI'First
        or else Redirect_URI'Last - Colon < 3
        or else Redirect_URI (Colon + 1) /= '/'
        or else Redirect_URI (Colon + 2) /= '/'
      then
         return "";
      end if;

      Last := Redirect_URI'Last;
      for Index in Colon + 3 .. Redirect_URI'Last loop
         if Redirect_URI (Index) in '/' | '?' | '#' then
            Last := Index - 1;
            exit;
         end if;
      end loop;

      if Last < Colon + 3 or else Last - Redirect_URI'First >= 255 then
         return "";
      end if;

      for Index in Redirect_URI'First .. Last loop
         if not Is_Form_Source_Character (Redirect_URI (Index)) then
            return "";
         end if;

         pragma Loop_Invariant
           (for all Seen in Redirect_URI'First .. Index =>
              Is_Form_Source_Character (Redirect_URI (Seen)));
      end loop;

      return Redirect_URI (Redirect_URI'First .. Last);
   end OAuth_Redirect_Form_Source;

   function OAuth_State_Provided (State : String) return Boolean is
   begin
      return Stabbypossum_String_Helpers.Is_Present (State);
   end OAuth_State_Provided;
end Stabbypossum_OAuth_Helpers;
