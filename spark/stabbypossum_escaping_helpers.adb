with Stabbypossum_String_Helpers;

package body Stabbypossum_Escaping_Helpers
  with SPARK_Mode
is

   function Find_Markdown_Separator (Value : String) return Natural
     with
       Global => null,
       Post =>
         (if Find_Markdown_Separator'Result /= 0 then
            Find_Markdown_Separator'Result in Value'First .. Value'Last - 1
            and then Value (Find_Markdown_Separator'Result) = ']'
            and then Value (Find_Markdown_Separator'Result + 1) = '(')
   is
   begin
      if Value'Length < 2 then
         return 0;
      end if;

      for I in Value'First .. Value'Last - 1 loop
         if Value (I) = ']' and then Value (I + 1) = '(' then
            return I;
         end if;

         pragma Loop_Invariant
           (for all Seen in Value'First .. I =>
              not (Seen + 1 <= Value'Last
                   and then Value (Seen) = ']'
                   and then Value (Seen + 1) = '('));
      end loop;

      return 0;
   end Find_Markdown_Separator;

   function HTML_Encode (Value : String) return String is
      Result : String (1 .. Value'Length * 6) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         case Value (I) is
            when '&' =>
               Result (Last + 1 .. Last + 5) := "&amp;";
               Last := Last + 5;
            when '<' =>
               Result (Last + 1 .. Last + 4) := "&lt;";
               Last := Last + 4;
            when '>' =>
               Result (Last + 1 .. Last + 4) := "&gt;";
               Last := Last + 4;
            when '"' =>
               Result (Last + 1 .. Last + 6) := "&quot;";
               Last := Last + 6;
            when others =>
               Last := Last + 1;
               Result (Last) := Value (I);
         end case;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 6);
      end loop;

      return Result (1 .. Last);
   end HTML_Encode;

   function Escape_Emoji_Replacement_Text (Value : String) return String is
      Result : String (1 .. Value'Length * 6) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         case Value (I) is
            when '<' =>
               Result (Last + 1 .. Last + 4) := "&lt;";
               Last := Last + 4;
            when '>' =>
               Result (Last + 1 .. Last + 4) := "&gt;";
               Last := Last + 4;
            when '"' =>
               Result (Last + 1 .. Last + 6) := "&quot;";
               Last := Last + 6;
            when others =>
               Last := Last + 1;
               Result (Last) := Value (I);
         end case;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 6);
      end loop;

      return Result (1 .. Last);
   end Escape_Emoji_Replacement_Text;

   function OAuth_HTML_String (Value : String) return String is
      Result : String (1 .. Value'Length * 6) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         case Value (I) is
            when '&' =>
               Result (Last + 1 .. Last + 5) := "&amp;";
               Last := Last + 5;
            when '<' =>
               Result (Last + 1 .. Last + 4) := "&lt;";
               Last := Last + 4;
            when '>' =>
               Result (Last + 1 .. Last + 4) := "&gt;";
               Last := Last + 4;
            when '"' =>
               Result (Last + 1 .. Last + 6) := "&quot;";
               Last := Last + 6;
            when others =>
               Last := Last + 1;
               Result (Last) := Value (I);
         end case;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 6);
      end loop;

      return Result (1 .. Last);
   end OAuth_HTML_String;

   function UI_HTML_String (Value : String) return String is
      Result : String (1 .. Value'Length * 6) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         case Value (I) is
            when '&' =>
               Result (Last + 1 .. Last + 5) := "&amp;";
               Last := Last + 5;
            when '<' =>
               Result (Last + 1 .. Last + 4) := "&lt;";
               Last := Last + 4;
            when '>' =>
               Result (Last + 1 .. Last + 4) := "&gt;";
               Last := Last + 4;
            when '"' =>
               Result (Last + 1 .. Last + 6) := "&quot;";
               Last := Last + 6;
            when ''' =>
               Result (Last + 1 .. Last + 5) := "&#39;";
               Last := Last + 5;
            when others =>
               Last := Last + 1;
               Result (Last) := Value (I);
         end case;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 6);
      end loop;

      return Result (1 .. Last);
   end UI_HTML_String;

   function URL_Query_Encode (Value : String) return String is
      Hex    : constant String := "0123456789ABCDEF";
      Result : String (1 .. Value'Length * 3) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         declare
            Ch : constant Character := Value (I);
         begin
            if (Ch in 'A' .. 'Z')
              or else (Ch in 'a' .. 'z')
              or else (Ch in '0' .. '9')
              or else Ch = '-' or else Ch = '.'
              or else Ch = '_' or else Ch = '~'
            then
               Last := Last + 1;
               Result (Last) := Ch;
            else
               declare
                  Code : constant Natural := Character'Pos (Ch);
               begin
                  Result (Last + 1) := '%';
                  Result (Last + 2) := Hex (Hex'First + Code / 16);
                  Result (Last + 3) := Hex (Hex'First + Code mod 16);
                  Last := Last + 3;
               end;
            end if;
         end;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 3);
      end loop;

      return Result (1 .. Last);
   end URL_Query_Encode;

   function Protect_Tag_Chars (Value : String) return String is
      Result : String (1 .. Value'Length * 5) := (others => ' ');
      Last   : Natural := 0;
   begin
      for I in Value'Range loop
         case Value (I) is
            when '#' =>
               Result (Last + 1 .. Last + 5) := "&#35;";
               Last := Last + 5;
            when '@' =>
               Result (Last + 1 .. Last + 5) := "&#64;";
               Last := Last + 5;
            when '&' =>
               Result (Last + 1 .. Last + 5) := "&amp;";
               Last := Last + 5;
            when '"' =>
               Result (Last + 1 .. Last + 5) := "&#34;";
               Last := Last + 5;
            when '<' =>
               Result (Last + 1 .. Last + 5) := "&#60;";
               Last := Last + 5;
            when '>' =>
               Result (Last + 1 .. Last + 5) := "&#62;";
               Last := Last + 5;
            when others =>
               Last := Last + 1;
               Result (Last) := Value (I);
         end case;

         pragma Loop_Invariant (Last <= (I - Value'First + 1) * 5);
      end loop;

      return Result (1 .. Last);
   end Protect_Tag_Chars;

   function Strip_URL_Trailing (Value : String) return String is
   begin
      if Value'Length = 0 then
         return "";
      end if;

      declare
         Last : Natural := Value'Last;
      begin
         while Last >= Value'First
           and then (Value (Last) = '.'
                     or else Value (Last) = ','
                     or else Value (Last) = ')')
         loop
            Last := Last - 1;
            pragma Loop_Invariant (Last in Value'First - 1 .. Value'Last);
         end loop;

         if Last < Value'First then
            return "";
         end if;

         return Value (Value'First .. Last);
      end;
   end Strip_URL_Trailing;

   function Format_Markdown_Link (Value : String) return String is
      Sep : constant Natural := Find_Markdown_Separator (Value);
   begin
      if Sep = 0
        or else Value'Length < 4
        or else Value (Value'Last) /= ')'
      then
         return Value;
      end if;

      declare
         Raw_URL : constant String := Value (Sep + 2 .. Value'Last - 1);
         Name    : constant String :=
           Protect_Tag_Chars (Value (Value'First + 1 .. Sep - 1));
      begin
         -- Only http/https may become a clickable href -- anything else
         -- (javascript:, data:, vbscript:, ...) renders as plain escaped
         -- text instead of a link, never as an anchor an attacker's
         -- markdown could turn into script execution on click.
         if not Stabbypossum_String_Helpers.Is_HTTP_URL (Raw_URL) then
            return Name;
         end if;

         return
           "<a href=""" & Protect_Tag_Chars (Raw_URL) & """>"
           & Name & "</a>";
      end;
   end Format_Markdown_Link;

   function Format_URL (Value : String) return String is
      Display : constant String := Protect_Tag_Chars (Value);
      Href    : constant String := Strip_URL_Trailing (Display);
   begin
      if Href = "" or else not Stabbypossum_String_Helpers.Is_HTTP_URL (Value)
      then
         return Display;
      end if;

      return
        "<a href=""" & Href & """ target=""_blank"">"
        & Display
        & "</a>";
   end Format_URL;

   function Strip_HTML (Value : String) return String is
      Result     : String (1 .. Value'Length) := (others => ' ');
      Last       : Natural := 0;
      In_Tag     : Boolean := False;
      Last_Space : Boolean := False;
   begin
      for I in Value'Range loop
         declare
            Ch : constant Character := Value (I);
         begin
            if Ch = '<' then
               In_Tag := True;
               if not Last_Space then
                  Last := Last + 1;
                  Result (Last) := ' ';
                  Last_Space := True;
               end if;
            elsif Ch = '>' then
               In_Tag := False;
               if not Last_Space then
                  Last := Last + 1;
                  Result (Last) := ' ';
                  Last_Space := True;
               end if;
            elsif not In_Tag then
               if Ch = ' ' or else Ch = ASCII.HT
                 or else Ch = ASCII.LF or else Ch = ASCII.CR
               then
                  if not Last_Space then
                     Last := Last + 1;
                     Result (Last) := ' ';
                     Last_Space := True;
                  end if;
               else
                  Last := Last + 1;
                  Result (Last) := Ch;
                  Last_Space := False;
               end if;
            end if;
         end;

         pragma Loop_Invariant (Last <= I - Value'First + 1);
      end loop;

      return Result (1 .. Last);
   end Strip_HTML;

   Max_Code_Point : constant := 16#10FFFF#;

   type Entity is record
      --  Characters from the '&' to the ';', both included; 0 when there
      --  is no entity at that place.
      Used : Natural := 0;
      Code : Natural := 0;
   end record;

   function Entity_At (Value : String; K : Natural) return Entity
     with
       Global => null,
       Pre  => Value'Length <= Max_Escape_Input_Length
         and then K < Value'Length,
       Post => Entity_At'Result.Used = 0
         or else (Entity_At'Result.Used in 3 .. 12
                  and then K + Entity_At'Result.Used <= Value'Length
                  and then Entity_At'Result.Code in 1 .. Max_Code_Point);

   function Entity_At (Value : String; K : Natural) return Entity is
      Start : constant Positive := Value'First + K;
      Semi  : Natural := 0;
      Code  : Natural := 0;
   begin
      for J in 1 .. 11 loop
         exit when K + J >= Value'Length;
         if Value (Start + J) = ';' then
            Semi := J;
            exit;
         end if;
      end loop;
      if Semi < 2 then
         return (Used => 0, Code => 0);
      end if;

      declare
         Name : constant String := Value (Start + 1 .. Start + Semi - 1);
      begin
         if Name = "amp" then
            Code := 38;
         elsif Name = "lt" then
            Code := 60;
         elsif Name = "gt" then
            Code := 62;
         elsif Name = "quot" then
            Code := 34;
         elsif Name = "apos" then
            Code := 39;
         elsif Name = "nbsp" then
            Code := 32;
         elsif Name'Length >= 2 and then Name (Name'First) = '#' then
            declare
               Hex   : constant Boolean :=
                 Name (Name'First + 1) = 'x' or else Name (Name'First + 1) = 'X';
               First : constant Positive :=
                 (if Hex then Name'First + 2 else Name'First + 1);
               Digit : Natural;
            begin
               if First > Name'Last then
                  return (Used => 0, Code => 0);
               end if;
               for I in First .. Name'Last loop
                  pragma Loop_Invariant (Code <= Max_Code_Point);
                  case Name (I) is
                     when '0' .. '9' =>
                        Digit := Character'Pos (Name (I)) - Character'Pos ('0');
                     when 'a' .. 'f' =>
                        if not Hex then
                           return (Used => 0, Code => 0);
                        end if;
                        Digit := Character'Pos (Name (I)) - Character'Pos ('a') + 10;
                     when 'A' .. 'F' =>
                        if not Hex then
                           return (Used => 0, Code => 0);
                        end if;
                        Digit := Character'Pos (Name (I)) - Character'Pos ('A') + 10;
                     when others =>
                        return (Used => 0, Code => 0);
                  end case;
                  Code := Code * (if Hex then 16 else 10) + Digit;
                  if Code > Max_Code_Point then
                     return (Used => 0, Code => 0);
                  end if;
               end loop;
            end;
            if Code = 0 or else Code in 16#D800# .. 16#DFFF# then
               return (Used => 0, Code => 0);
            end if;
         else
            return (Used => 0, Code => 0);
         end if;
      end;
      return (Used => Semi + 1, Code => Code);
   end Entity_At;

   function Decode_HTML_Entities (Value : String) return String is
      Result : String (1 .. Value'Length) := (others => ' ');
      Last   : Natural := 0;
      K      : Natural := 0;
   begin
      while K < Value'Length loop
         pragma Loop_Invariant (Last <= K);
         pragma Loop_Variant (Increases => K);
         declare
            Found : constant Entity :=
              (if Value (Value'First + K) = '&' then Entity_At (Value, K)
               else (Used => 0, Code => 0));
            Code  : constant Natural := Found.Code;
            Size  : constant Positive :=
              (if Code < 16#80# then 1
               elsif Code < 16#800# then 2
               elsif Code < 16#10000# then 3
               else 4);
         begin
            if Found.Used > 0 and then Size <= Found.Used then
               case Size is
                  when 1 =>
                     Result (Last + 1) := Character'Val (Code);
                  when 2 =>
                     Result (Last + 1) := Character'Val (16#C0# + Code / 16#40#);
                     Result (Last + 2) := Character'Val (16#80# + Code mod 16#40#);
                  when 3 =>
                     Result (Last + 1) := Character'Val (16#E0# + Code / 16#1000#);
                     Result (Last + 2) :=
                       Character'Val (16#80# + (Code / 16#40#) mod 16#40#);
                     Result (Last + 3) := Character'Val (16#80# + Code mod 16#40#);
                  when others =>
                     Result (Last + 1) := Character'Val (16#F0# + Code / 16#40000#);
                     Result (Last + 2) :=
                       Character'Val (16#80# + (Code / 16#1000#) mod 16#40#);
                     Result (Last + 3) :=
                       Character'Val (16#80# + (Code / 16#40#) mod 16#40#);
                     Result (Last + 4) := Character'Val (16#80# + Code mod 16#40#);
               end case;
               Last := Last + Size;
               K := K + Found.Used;
            else
               Last := Last + 1;
               Result (Last) := Value (Value'First + K);
               K := K + 1;
            end if;
         end;
      end loop;
      return Result (1 .. Last);
   end Decode_HTML_Entities;

end Stabbypossum_Escaping_Helpers;
