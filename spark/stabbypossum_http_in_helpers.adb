with Stabbypossum_HTTP_Helpers;
with Stabbypossum_String_Helpers;
with Stabbypossum_URL_Helpers;

package body Stabbypossum_HTTP_In_Helpers
  with SPARK_Mode
is
   function Inbound_Accepted
     (Result : Inbound_Check_Result) return Boolean is
   begin
      return Result.Status = Inbound_OK;
   end Inbound_Accepted;

   function Has_Control_Character (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Stabbypossum_HTTP_Helpers.Is_Control_Character (Value (Index)) then
            return True;
         end if;
      end loop;

      return False;
   end Has_Control_Character;

   function Safe_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then not Has_Control_Character (Value);
   end Safe_Content_Type;

   function Safe_Accept_Header (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Accept_Length
        and then not Has_Control_Character (Value);
   end Safe_Accept_Header;

   function Is_JSON_Content_Type (Value : String) return Boolean is
   begin
      return Safe_Content_Type (Value)
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/json")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/jrd+json"));
   end Is_JSON_Content_Type;

   function Is_Activity_JSON_Content_Type (Value : String) return Boolean is
   begin
      return Safe_Content_Type (Value)
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/activity+json")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/ld+json"));
   end Is_Activity_JSON_Content_Type;

   function Is_HTTP_OWS (Ch : Character) return Boolean is
   begin
      return Ch = ' ';
   end Is_HTTP_OWS;

   function Activity_Accept_Item_Matches
     (Value       : String;
      First_Index : Positive;
      Last_Index  : Positive) return Boolean
   is
      First : Natural := First_Index;
      Last  : Natural := Last_Index;
   begin
      if First_Index not in Value'Range
        or else Last_Index not in Value'Range
        or else First_Index > Last_Index
      then
         return False;
      end if;

      while First in Value'Range
        and then First <= Last
        and then Is_HTTP_OWS (Value (First))
      loop
         if First = Natural'Last then
            return False;
         end if;

         First := First + 1;
      end loop;

      while Last in Value'Range
        and then Last >= First
        and then Is_HTTP_OWS (Value (Last))
      loop
         Last := Last - 1;
      end loop;

      if First not in Value'Range
        or else Last not in Value'Range
        or else First > Last
      then
         return False;
      end if;

      return Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Value (First .. Last), "application/activity+json")
        or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Value (First .. Last), "application/ld+json");
   end Activity_Accept_Item_Matches;

   function Is_Activity_JSON_Accept_Header (Value : String) return Boolean is
      Item_First : Positive;
   begin
      if Value'Length = 0 or else not Safe_Accept_Header (Value) then
         return False;
      end if;

      Item_First := Value'First;
      for Index in Value'Range loop
         if Value (Index) = ',' then
            if Index > Item_First
              and then Activity_Accept_Item_Matches
                (Value, Item_First, Index - 1)
            then
               return True;
            end if;

            if Index < Value'Last then
               Item_First := Index + 1;
            end if;
         end if;
      end loop;

      return Activity_Accept_Item_Matches (Value, Item_First, Value'Last);
   end Is_Activity_JSON_Accept_Header;

   function Has_Activity_JSON_Accept_Fragment
     (Value : String) return Boolean
   is
   begin
      return Safe_Accept_Header (Value)
        and then
          (Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
             (Value, "application/activity+json")
           or else Stabbypossum_String_Helpers.Contains_ASCII_Case_Insensitive
             (Value, "application/ld+json"));
   end Has_Activity_JSON_Accept_Fragment;

   function Is_Form_Content_Type (Value : String) return Boolean is
   begin
      return Safe_Content_Type (Value)
        and then Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Value, "application/x-www-form-urlencoded");
   end Is_Form_Content_Type;

   function Is_Multipart_Content_Type (Value : String) return Boolean is
   begin
      return Safe_Content_Type (Value)
        and then Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Value, "multipart/form-data");
   end Is_Multipart_Content_Type;

   function Is_Text_Content_Type (Value : String) return Boolean is
   begin
      return Safe_Content_Type (Value)
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "text/plain")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "text/html"));
   end Is_Text_Content_Type;

   function Is_Allowed_Content_Type
     (Content_Type : String;
      Kind         : Request_Body_Kind) return Boolean
   is
   begin
      case Kind is
         when ActivityPub_JSON_Request =>
            return Is_Activity_JSON_Content_Type (Content_Type);
         when Generic_JSON_Request =>
            return Is_JSON_Content_Type (Content_Type);
         when Form_Request =>
            return Is_Form_Content_Type (Content_Type);
         when Multipart_Request =>
            return Is_Multipart_Content_Type (Content_Type);
         when Text_Request =>
            return Is_Text_Content_Type (Content_Type);
         when Mastodon_API_Request =>
            return Is_JSON_Content_Type (Content_Type)
              or else Is_Form_Content_Type (Content_Type)
              or else Is_Multipart_Content_Type (Content_Type);
      end case;
   end Is_Allowed_Content_Type;

   function Max_Body_Length
     (Content_Type : String;
      Kind         : Request_Body_Kind) return Natural
   is
   begin
      case Kind is
         when ActivityPub_JSON_Request =>
            return Max_Activity_JSON_Length;
         when Generic_JSON_Request =>
            return Max_Generic_JSON_Length;
         when Form_Request =>
            return Max_Form_Length;
         when Multipart_Request =>
            return Max_Multipart_Length;
         when Text_Request =>
            return Max_Text_Length;
         when Mastodon_API_Request =>
            if Is_Multipart_Content_Type (Content_Type) then
               return Max_Multipart_Length;
            elsif Is_Form_Content_Type (Content_Type) then
               return Max_Form_Length;
            elsif Is_JSON_Content_Type (Content_Type)
              or else Is_Activity_JSON_Content_Type (Content_Type)
            then
               return Max_Generic_JSON_Length;
            else
               return 0;
            end if;
      end case;
   end Max_Body_Length;

   function Check_Inbound_Body
     (Content_Type : String;
      Body_Length  : Natural;
      Kind         : Request_Body_Kind;
      Allow_Empty  : Boolean := False) return Inbound_Check_Result
   is
   begin
      if Body_Length = 0 and then Allow_Empty then
         return (Status => Inbound_OK);
      end if;

      if Content_Type = "" then
         return (Status => Inbound_Missing_Content_Type);
      end if;

      if not Is_Allowed_Content_Type (Content_Type, Kind) then
         return (Status => Inbound_Bad_Content_Type);
      end if;

      if Body_Length > Max_Body_Length (Content_Type, Kind) then
         return (Status => Inbound_Too_Large);
      end if;

      if Body_Length = 0 then
         return (Status => Inbound_Empty_Body);
      end if;

      return (Status => Inbound_OK);
   end Check_Inbound_Body;

   function Is_Canonical_ActivityPub_Host
     (Request_Host   : String;
      Canonical_Host : String) return Boolean
   is
   begin
      if Request_Host'Length = 0
        or else Canonical_Host'Length = 0
        or else Request_Host'Length > Stabbypossum_URL_Helpers.Max_URL_Length
        or else Canonical_Host'Length > Stabbypossum_URL_Helpers.Max_URL_Length
      then
         return False;
      end if;

      return Stabbypossum_URL_Helpers.Normalize_Host (Request_Host)
        = Stabbypossum_URL_Helpers.Normalize_Host (Canonical_Host);
   end Is_Canonical_ActivityPub_Host;
end Stabbypossum_HTTP_In_Helpers;
