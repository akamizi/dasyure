with Stabbypossum_HTTP_Helpers;

package body Stabbypossum_HTTP_Out_Helpers
  with SPARK_Mode
is
   function Scheme_Length (URL : String) return Natural is
   begin
      if Stabbypossum_String_Helpers.Starts_With (URL, "https://") then
         return 8;
      elsif Stabbypossum_String_Helpers.Starts_With (URL, "http://") then
         return 7;
      end if;

      return 0;
   end Scheme_Length;

   function Has_Control_Character (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Stabbypossum_HTTP_Helpers.Is_Control_Character (Value (Index)) then
            return True;
         end if;
      end loop;

      return False;
   end Has_Control_Character;

   function Has_Unsafe_URL_Character (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Stabbypossum_HTTP_Helpers.Is_Control_Character (Value (Index))
           or else Value (Index) = ' '
           or else Value (Index) = '\'
           or else Value (Index) = '#'
           or else Value (Index) = '"'
           or else Value (Index) = '<'
           or else Value (Index) = '>'
           or else Value (Index) = '`'
           or else Value (Index) = '{'
           or else Value (Index) = '}'
           or else Value (Index) = '|'
         then
            return True;
         end if;
      end loop;

      return False;
   end Has_Unsafe_URL_Character;

   function Has_Dangerous_Percent_Encoding (Value : String) return Boolean is
   begin
      return Stabbypossum_HTTP_Helpers.Has_Dangerous_Percent_Encoding (Value);
   end Has_Dangerous_Percent_Encoding;

   function Has_Host (URL : String) return Boolean is
      Scheme : constant Natural := Scheme_Length (URL);
      Pos    : Natural := 0;
      Count  : Natural := 0;
   begin
      if URL'Length > Max_URL_Length then
         return False;
      end if;

      if Scheme = 0 then
         return False;
      end if;

      for Index in URL'Range loop
         if Pos >= Max_URL_Length then
            return False;
         end if;
         Pos := Pos + 1;

         if Pos > Scheme then
            if URL (Index) = '/' or else URL (Index) = '?' then
               return Count > 0;
            end if;

            if Count >= Max_URL_Length then
               return False;
            end if;
            Count := Count + 1;
         end if;
      end loop;

      return Count > 0;
   end Has_Host;

   function Has_Authority_Userinfo (URL : String) return Boolean is
      Scheme : constant Natural := Scheme_Length (URL);
      Pos    : Natural := 0;
   begin
      if URL'Length > Max_URL_Length then
         return True;
      end if;

      if Scheme = 0 then
         return False;
      end if;

      for Index in URL'Range loop
         if Pos >= Max_URL_Length then
            return True;
         end if;
         Pos := Pos + 1;

         if Pos > Scheme then
            if URL (Index) = '/' or else URL (Index) = '?' then
               return False;
            elsif URL (Index) = '@' then
               return True;
            end if;
         end if;
      end loop;

      return False;
   end Has_Authority_Userinfo;

   function Has_Path_Traversal (URL : String) return Boolean is
      Scheme       : constant Natural := Scheme_Length (URL);
      Pos          : Natural := 0;
      In_Authority : Boolean := True;
      In_Path      : Boolean := False;
      Prev_Slash   : Boolean := False;
      Segment_Len  : Natural := 0;
      Segment_Dots : Natural := 0;
   begin
      if URL'Length > Max_URL_Length then
         return True;
      end if;

      if Scheme = 0 then
         return False;
      end if;

      for Index in URL'Range loop
         if Pos >= Max_URL_Length then
            return True;
         end if;
         Pos := Pos + 1;

         if Pos > Scheme then
            if In_Authority then
               if URL (Index) = '?' then
                  return False;
               elsif URL (Index) = '/' then
                  In_Authority := False;
                  In_Path := True;
                  Prev_Slash := True;
               end if;
            elsif In_Path then
               if URL (Index) = '?' then
                  return (Segment_Len = 1 and then Segment_Dots = 1)
                    or else (Segment_Len = 2 and then Segment_Dots = 2);
               elsif URL (Index) = '/' then
                  if Prev_Slash
                    or else (Segment_Len = 1 and then Segment_Dots = 1)
                    or else (Segment_Len = 2 and then Segment_Dots = 2)
                  then
                     return True;
                  end if;

                  Prev_Slash := True;
                  Segment_Len := 0;
                  Segment_Dots := 0;
               else
                  Prev_Slash := False;
                  if Segment_Len >= Max_URL_Length then
                     return True;
                  end if;
                  Segment_Len := Segment_Len + 1;
                  if URL (Index) = '.' then
                     if Segment_Dots >= Max_URL_Length then
                        return True;
                     end if;
                     Segment_Dots := Segment_Dots + 1;
                  end if;
               end if;
            end if;
         end if;
      end loop;

      return In_Path
        and then
          ((Segment_Len = 1 and then Segment_Dots = 1)
           or else (Segment_Len = 2 and then Segment_Dots = 2));
   end Has_Path_Traversal;

   function Is_Safe_Remote_URL (URL : String) return Boolean is
   begin
      if URL'Length < 8 or else URL'Length > Max_URL_Length then
         return False;
      end if;

      if not Stabbypossum_String_Helpers.Is_HTTP_URL (URL) then
         return False;
      end if;

      if not Has_Host (URL) then
         return False;
      end if;

      return not Has_Unsafe_URL_Character (URL)
        and then not Has_Dangerous_Percent_Encoding (URL)
        and then not Has_Authority_Userinfo (URL)
        and then not Has_Path_Traversal (URL);
   end Is_Safe_Remote_URL;

   function Is_Safe_Header_Value
     (Value : String;
      Limit : Natural := Max_Header_Value_Length) return Boolean
   is
   begin
      return Value'Length <= Limit
        and then not Has_Control_Character (Value);
   end Is_Safe_Header_Value;

   function Is_JSON_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/json")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/jrd+json")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Base_Ends_With
             (Value, "+json"));
   end Is_JSON_Content_Type;

   function Is_Activity_JSON_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/activity+json")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/ld+json"));
   end Is_Activity_JSON_Content_Type;

   function Is_HTML_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then Stabbypossum_HTTP_Helpers.Content_Type_Matches
          (Value, "text/html");
   end Is_HTML_Content_Type;

   function Is_RSS_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/rss+xml")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/xml")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "application/atom+xml")
           or else Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "text/xml"));
   end Is_RSS_Content_Type;

   function Is_Text_Content_Type (Value : String) return Boolean is
   begin
      return Value'Length <= Max_Content_Type_Length
        and then
          (Stabbypossum_HTTP_Helpers.Content_Type_Matches
             (Value, "text/plain")
           or else Stabbypossum_String_Helpers.Starts_With (Value, "text/"));
   end Is_Text_Content_Type;

   function Max_Body_Length (Kind : Response_Kind) return Natural is
   begin
      case Kind is
         when Activity_JSON_Response =>
            return Max_Activity_JSON_Body_Length;
         when Webfinger_JSON_Response | Generic_JSON_Response =>
            return Max_JSON_Body_Length;
         when HTML_Response =>
            return Max_HTML_Body_Length;
         when RSS_Response | Feed_Response =>
            return Max_RSS_Body_Length;
         when Text_Response =>
            return Max_Text_Body_Length;
         when Delivery_Response =>
            return Max_Delivery_Body_Length;
      end case;
   end Max_Body_Length;

   function Is_Trusted_Response
     (Status       : Integer;
      Content_Type : String;
      Body_Length  : Natural;
      Kind         : Response_Kind) return Boolean
   is
   begin
      if Body_Length > Max_Body_Length (Kind) then
         return False;
      end if;

      if Content_Type'Length > Max_Content_Type_Length
        or else Has_Control_Character (Content_Type)
      then
         return False;
      end if;

      if Status < 200 or else Status > 299 then
         if Body_Length = 0 then
            return True;
         end if;

         --  A non-success status is still a valid HTTP outcome.  Its body is
         --  never treated as the requested resource, but accepting the usual
         --  bounded error representations keeps an ordinary 404/410 from
         --  being mislabeled as a hostile response.
         return Is_Activity_JSON_Content_Type (Content_Type)
           or else Is_JSON_Content_Type (Content_Type)
           or else Is_HTML_Content_Type (Content_Type)
           or else Is_Text_Content_Type (Content_Type);
      end if;

      case Kind is
         when Activity_JSON_Response =>
            return Is_Activity_JSON_Content_Type (Content_Type);
         when Webfinger_JSON_Response | Generic_JSON_Response =>
            return Is_JSON_Content_Type (Content_Type);
         when HTML_Response =>
            return Is_HTML_Content_Type (Content_Type);
         when RSS_Response =>
            return Is_RSS_Content_Type (Content_Type);
         when Feed_Response =>
            return Is_RSS_Content_Type (Content_Type)
              or else Is_JSON_Content_Type (Content_Type);
         when Text_Response =>
            return Is_Text_Content_Type (Content_Type);
         when Delivery_Response =>
            return Content_Type = ""
              or else Is_Activity_JSON_Content_Type (Content_Type)
              or else Is_JSON_Content_Type (Content_Type)
              or else Is_HTML_Content_Type (Content_Type)
              or else Is_Text_Content_Type (Content_Type);
      end case;
   end Is_Trusted_Response;
end Stabbypossum_HTTP_Out_Helpers;
