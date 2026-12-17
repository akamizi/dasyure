package body Dasyure_HTTP_Helpers
  with SPARK_Mode
is
   function Is_Control_Character (Ch : Character) return Boolean is
   begin
      return Character'Pos (Ch) < 32 or else Character'Pos (Ch) = 127;
   end Is_Control_Character;

   function Has_Control_Character (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Is_Control_Character (Value (Index)) then
            return True;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index =>
              not Is_Control_Character (Value (Seen)));
      end loop;

      return False;
   end Has_Control_Character;

   function Has_Backslash (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Value (Index) = '\' then
            return True;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index => Value (Seen) /= '\');
      end loop;

      return False;
   end Has_Backslash;

   function Has_Fragment_Mark (Value : String) return Boolean is
   begin
      for Index in Value'Range loop
         if Value (Index) = '#' then
            return True;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. Index => Value (Seen) /= '#');
      end loop;

      return False;
   end Has_Fragment_Mark;

   function Has_Double_Slash (Path : String) return Boolean is
   begin
      if Path'Length < 2 then
         return False;
      end if;

      for Index in Path'First .. Path'Last - 1 loop
         if Path (Index) = '/' and then Path (Index + 1) = '/' then
            return True;
         end if;
      end loop;

      return False;
   end Has_Double_Slash;

   function At_Component_Start
     (Path  : String;
      Index : Positive) return Boolean
   is
   begin
      return Index in Path'Range
        and then (Index = Path'First or else Path (Index - 1) = '/');
   end At_Component_Start;

   function At_Component_End
     (Path  : String;
      Index : Positive) return Boolean
   is
   begin
      return Index in Path'Range
        and then (Index = Path'Last or else Path (Index + 1) = '/');
   end At_Component_End;

   function Has_Dot_Component (Path : String) return Boolean is
   begin
      for Index in Path'Range loop
         if Path (Index) = '.'
           and then At_Component_Start (Path, Index)
           and then At_Component_End (Path, Index)
         then
            return True;
         end if;
      end loop;

      return False;
   end Has_Dot_Component;

   function Has_Parent_Component (Path : String) return Boolean is
   begin
      if Path'Length < 2 then
         return False;
      end if;

      for Index in Path'First .. Path'Last - 1 loop
         if Path (Index) = '.'
           and then Path (Index + 1) = '.'
           and then At_Component_Start (Path, Index)
           and then
             (Index + 1 = Path'Last or else Path (Index + 2) = '/')
         then
            return True;
         end if;
      end loop;

      return False;
   end Has_Parent_Component;

   function Is_Dangerous_Escape
     (First_Hex  : Character;
      Second_Hex : Character) return Boolean
   is
   begin
      return
        (First_Hex = '2'
         and then
           (Second_Hex = 'e'
            or else Second_Hex = 'E'
            or else Second_Hex = 'f'
            or else Second_Hex = 'F'))
        or else
          (First_Hex = '5'
           and then (Second_Hex = 'c' or else Second_Hex = 'C'));
   end Is_Dangerous_Escape;

   function Has_Dangerous_Percent_Encoding (Path : String) return Boolean is
   begin
      if Path'Length < 3 then
         return False;
      end if;

      for Index in Path'First .. Path'Last - 2 loop
         if Path (Index) = '%'
           and then Dasyure_String_Helpers.Is_Hex_Character
             (Path (Index + 1))
           and then Dasyure_String_Helpers.Is_Hex_Character
             (Path (Index + 2))
           and then Is_Dangerous_Escape
             (Path (Index + 1), Path (Index + 2))
         then
            return True;
         end if;
      end loop;

      return False;
   end Has_Dangerous_Percent_Encoding;

   --  A bounded "admin" segment at Index is the URI's leading segment --
   --  i.e. it is functioning as a username (as in a local profile route
   --  "/<uid>[/rest]" or "/users/<uid>[/rest]"), not as the admin route
   --  marker that must follow a username -- when it starts right at the
   --  beginning of the path, or right after a leading "/users/" prefix.
   function Is_Leading_Username_Segment
     (Path  : String;
      Index : Positive) return Boolean
   is
   begin
      if Index = Path'First then
         return True;
      end if;

      return Path'Length >= 8
        and then Index = Path'First + 6
        and then Path (Path'First .. Path'First + 6) = "/users/";
   end Is_Leading_Username_Segment;

   function Is_Admin_UI_URI (URI : String) return Boolean is
      Path : constant String := Dasyure_String_Helpers.Strip_Query (URI);
   begin
      if Path'Length < 6 then
         return False;
      end if;

      for Index in Path'First .. Path'Last - 5 loop
         if Path (Index) = '/'
           and then Path (Index + 1) = 'a'
           and then Path (Index + 2) = 'd'
           and then Path (Index + 3) = 'm'
           and then Path (Index + 4) = 'i'
           and then Path (Index + 5) = 'n'
           and then
             (Index + 5 = Path'Last
              or else Path (Index + 6) = '/')
           and then not Is_Leading_Username_Segment (Path, Index)
         then
            return True;
         end if;
      end loop;

      return False;
   end Is_Admin_UI_URI;

   function Lower_ASCII (Ch : Character) return Character is
   begin
      if Ch in 'A' .. 'Z' then
         return Character'Val
           (Character'Pos (Ch) - Character'Pos ('A') + Character'Pos ('a'));
      end if;

      return Ch;
   end Lower_ASCII;

   function Content_Type_Base_Last (Value : String) return Natural is
   begin
      if Value'Length = 0 then
         return 0;
      end if;

      for Index in Value'Range loop
         if Value (Index) = ';' then
            if Index = Value'First then
               return 0;
            end if;

            return Index - 1;
         end if;
      end loop;

      return Value'Last;
   end Content_Type_Base_Last;

   function Content_Type_Matches
     (Value      : String;
      Media_Type : String) return Boolean
   is
      Value_Index : Integer := Value'First;
   begin
      if Value'Length = 0 or else Media_Type'Length = 0 then
         return False;
      end if;

      if Media_Type'Length > Value'Length then
         return False;
      end if;

      for Media_Index in Media_Type'Range loop
         pragma Loop_Invariant (Value_Index in Value'Range);
         pragma Loop_Invariant
           (Value_Index = Value'First + (Media_Index - Media_Type'First));

         if Lower_ASCII (Value (Value_Index)) /=
           Lower_ASCII (Media_Type (Media_Index))
         then
            return False;
         end if;

         if Media_Index < Media_Type'Last then
            if Value_Index = Value'Last then
               return False;
            end if;

            Value_Index := Value_Index + 1;
         end if;
      end loop;

      if Value_Index = Value'Last then
         return True;
      end if;

      return Value (Value_Index + 1) = ';';
   end Content_Type_Matches;

   function Content_Type_Base_Ends_With
     (Value  : String;
      Suffix : String) return Boolean
   is
      Base_Last   : Natural;
      Value_Index : Integer;
   begin
      if Value'Length = 0 or else Suffix'Length = 0 then
         return False;
      end if;

      Base_Last := Content_Type_Base_Last (Value);
      if Base_Last = 0 then
         return False;
      end if;

      if Base_Last < Value'First or else Base_Last > Value'Last then
         return False;
      end if;

      if Suffix'Length > Base_Last - Value'First + 1 then
         return False;
      end if;

      Value_Index := Base_Last;
      for Suffix_Index in reverse Suffix'Range loop
         pragma Loop_Invariant (Value_Index in Value'Range);

         if Lower_ASCII (Value (Value_Index)) /=
           Lower_ASCII (Suffix (Suffix_Index))
         then
            return False;
         end if;

         if Suffix_Index > Suffix'First then
            if Value_Index = Value'First then
               return False;
            end if;

            Value_Index := Value_Index - 1;
         end if;
      end loop;

      return True;
   end Content_Type_Base_Ends_With;

   function Is_Canonical_HTTP_Path (Path : String) return Boolean is
   begin
      if Path'Length = 0 then
         return False;
      end if;

      if Path (Path'First) /= '/' then
         return False;
      end if;

      return not Has_Control_Character (Path)
        and then not Has_Backslash (Path)
        and then not Has_Fragment_Mark (Path)
        and then not Has_Double_Slash (Path)
        and then not Has_Dot_Component (Path)
        and then not Has_Parent_Component (Path)
        and then not Has_Dangerous_Percent_Encoding (Path);
   end Is_Canonical_HTTP_Path;

   function Is_Canonical_Request_URI (URI : String) return Boolean is
   begin
      if URI'Length = 0 then
         return False;
      end if;

      if Has_Control_Character (URI)
        or else Has_Backslash (URI)
        or else Has_Fragment_Mark (URI)
      then
         return False;
      end if;

      return Is_Canonical_HTTP_Path
        (Dasyure_String_Helpers.Strip_Query (URI));
   end Is_Canonical_Request_URI;

   function Is_Dasyure_Static_Asset_URI (URI : String) return Boolean is
      Prefix : constant String := "/static/dasyure/";
   begin
      return Dasyure_String_Helpers.Starts_With (URI, Prefix);
   end Is_Dasyure_Static_Asset_URI;
end Dasyure_HTTP_Helpers;
