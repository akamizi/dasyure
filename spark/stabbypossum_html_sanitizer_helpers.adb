with Stabbypossum_Escaping_Helpers;
with Stabbypossum_String_Helpers;

package body Stabbypossum_Html_Sanitizer_Helpers
  with SPARK_Mode
is

   Max_Tag_Name_Length : constant := 12;
   --  Longest allowed tag name is "blockquote" (10 chars); 12 gives a
   --  little slack while still being a small, cheap bound. Any tag name
   --  scanned past this length simply fails to match the allowlist below
   --  (safe by construction -- it is stripped like any other unknown tag).

   type Tag_Kind is
     (Tag_None, Tag_P, Tag_Br, Tag_A, Tag_Span, Tag_Del,
      Tag_B, Tag_I, Tag_Em, Tag_Strong, Tag_U, Tag_S,
      Tag_Ul, Tag_Ol, Tag_Li, Tag_Blockquote, Tag_Code, Tag_Pre,
      --  A table is six tags or it is none: dropping one of them leaves
      --  cells in a row with nothing to align them, which is what a
      --  posted table looked like before these were here.  They are
      --  allowed for what this instance shows, not for what it sends --
      --  Mastodon's own allowlist has no tables and strips them either
      --  way.
      Tag_Table, Tag_Thead, Tag_Tbody, Tag_Tr, Tag_Th, Tag_Td);

   function Is_Tag_Name_Start (Ch : Character) return Boolean
     with Global => null
   is
   begin
      return Ch in 'a' .. 'z' or else Ch in 'A' .. 'Z';
   end Is_Tag_Name_Start;

   function Is_Tag_Name_Char (Ch : Character) return Boolean
     with Global => null
   is
   begin
      return Is_Tag_Name_Start (Ch);
   end Is_Tag_Name_Char;

   -- Bounded case-insensitive match against the fixed allowlist. A name
   -- longer than Max_Tag_Name_Length cannot match any literal below (they
   -- are all shorter), so it correctly falls through to Tag_None.
   function Classify_Tag_Name (Name : String) return Tag_Kind
     with Global => null
   is
      Normalized : String (1 .. Name'Length) := (others => ' ');
   begin
      for I in Name'Range loop
         declare
            Ch : Character := Name (I);
         begin
            if Ch in 'A' .. 'Z' then
               Ch := Character'Val (Character'Pos (Ch) + 32);
            end if;
            Normalized (I - Name'First + 1) := Ch;
         end;
      end loop;

      if Normalized = "p" then
         return Tag_P;
      elsif Normalized = "br" then
         return Tag_Br;
      elsif Normalized = "a" then
         return Tag_A;
      elsif Normalized = "span" then
         return Tag_Span;
      elsif Normalized = "del" then
         return Tag_Del;
      elsif Normalized = "b" then
         return Tag_B;
      elsif Normalized = "i" then
         return Tag_I;
      elsif Normalized = "em" then
         return Tag_Em;
      elsif Normalized = "strong" then
         return Tag_Strong;
      elsif Normalized = "u" then
         return Tag_U;
      elsif Normalized = "s" then
         return Tag_S;
      elsif Normalized = "ul" then
         return Tag_Ul;
      elsif Normalized = "ol" then
         return Tag_Ol;
      elsif Normalized = "li" then
         return Tag_Li;
      elsif Normalized = "blockquote" then
         return Tag_Blockquote;
      elsif Normalized = "code" then
         return Tag_Code;
      elsif Normalized = "pre" then
         return Tag_Pre;
      elsif Normalized = "table" then
         return Tag_Table;
      elsif Normalized = "thead" then
         return Tag_Thead;
      elsif Normalized = "tbody" then
         return Tag_Tbody;
      elsif Normalized = "tr" then
         return Tag_Tr;
      elsif Normalized = "th" then
         return Tag_Th;
      elsif Normalized = "td" then
         return Tag_Td;
      else
         return Tag_None;
      end if;
   end Classify_Tag_Name;

   function Open_Tag_Literal (Kind : Tag_Kind) return String
     with
       Global => null,
       Post => Open_Tag_Literal'Result'Length <= 14
   is
   begin
      case Kind is
         when Tag_P          => return "<p>";
         when Tag_Br         => return "<br>";
         when Tag_Span       => return "<span>";
         when Tag_Del        => return "<del>";
         when Tag_B          => return "<b>";
         when Tag_I          => return "<i>";
         when Tag_Em         => return "<em>";
         when Tag_Strong     => return "<strong>";
         when Tag_U          => return "<u>";
         when Tag_S          => return "<s>";
         when Tag_Ul         => return "<ul>";
         when Tag_Ol         => return "<ol>";
         when Tag_Li         => return "<li>";
         when Tag_Blockquote => return "<blockquote>";
         when Tag_Code       => return "<code>";
         when Tag_Pre        => return "<pre>";
         when Tag_Table      => return "<table>";
         when Tag_Thead      => return "<thead>";
         when Tag_Tbody      => return "<tbody>";
         when Tag_Tr         => return "<tr>";
         when Tag_Th         => return "<th>";
         when Tag_Td         => return "<td>";
         when Tag_A | Tag_None => return "";
      end case;
   end Open_Tag_Literal;

   function Close_Tag_Literal (Kind : Tag_Kind) return String
     with
       Global => null,
       Post => Close_Tag_Literal'Result'Length <= 14
   is
   begin
      case Kind is
         when Tag_P          => return "</p>";
         when Tag_Br         => return "";
         when Tag_A          => return "</a>";
         when Tag_Span       => return "</span>";
         when Tag_Del        => return "</del>";
         when Tag_B          => return "</b>";
         when Tag_I          => return "</i>";
         when Tag_Em         => return "</em>";
         when Tag_Strong     => return "</strong>";
         when Tag_U          => return "</u>";
         when Tag_S          => return "</s>";
         when Tag_Ul         => return "</ul>";
         when Tag_Ol         => return "</ol>";
         when Tag_Li         => return "</li>";
         when Tag_Blockquote => return "</blockquote>";
         when Tag_Code       => return "</code>";
         when Tag_Pre        => return "</pre>";
         when Tag_Table      => return "</table>";
         when Tag_Thead      => return "</thead>";
         when Tag_Tbody      => return "</tbody>";
         when Tag_Tr         => return "</tr>";
         when Tag_Th         => return "</th>";
         when Tag_Td         => return "</td>";
         when Tag_None       => return "";
      end case;
   end Close_Tag_Literal;

   -- First '>' at or after From, or 0 if there is none. Deliberately does
   -- not track quoted-attribute state: a literal '>' inside a quoted
   -- attribute value (e.g. a javascript: URL containing '>') ends the scan
   -- early. That is safe, not merely tolerated -- it means the attribute
   -- capture below sees a truncated interior, fails to find a
   -- well-formed quoted href, and falls back to a bare tag with no href;
   -- any leftover text is then emitted as ordinary escaped-by-construction
   -- text on the next iterations, never as revived markup.
   function Find_Tag_End (Value : String; From : Positive) return Natural
     with
       Global => null,
       Pre  =>
         From >= Value'First
         and then Value'Last <= Natural'Last - 4096
         and then From <= Value'Last + 1,
       Post =>
         (if Find_Tag_End'Result = 0 then
            (for all K in From .. Value'Last => Value (K) /= '>')
          else
            Find_Tag_End'Result in From .. Value'Last
            and then Value (Find_Tag_End'Result) = '>')
   is
   begin
      for I in From .. Value'Last loop
         if Value (I) = '>' then
            return I;
         end if;

         pragma Loop_Invariant (for all K in From .. I => Value (K) /= '>');
      end loop;

      return 0;
   end Find_Tag_End;

   function Is_Ident_Char (Ch : Character) return Boolean
     with Global => null
   is
   begin
      return Ch in 'a' .. 'z' or else Ch in 'A' .. 'Z'
        or else Ch in '0' .. '9' or else Ch = '-' or else Ch = '_';
   end Is_Ident_Char;

   -- Looks for a well-formed `href="..."` or `href='...'` attribute inside
   -- an <a ...> tag's interior (the text between the tag name and the
   -- closing '>'). Anything not shaped exactly like that -- unquoted,
   -- missing, malformed -- yields "" and the caller renders a bare <a>
   -- rather than guessing at an attacker-controlled unquoted value.
   function Find_Href_Raw (Interior : String) return String
     with
       Global => null,
       Pre  => Interior'Last <= Natural'Last - 4096,
       Post => Find_Href_Raw'Result'Length <= Interior'Length
   is
   begin
      if Interior'Length < 4 then
         return "";
      end if;

      for I in Interior'First .. Interior'Last - 3 loop
         if (Interior (I) = 'h' or else Interior (I) = 'H')
           and then (Interior (I + 1) = 'r' or else Interior (I + 1) = 'R')
           and then (Interior (I + 2) = 'e' or else Interior (I + 2) = 'E')
           and then (Interior (I + 3) = 'f' or else Interior (I + 3) = 'F')
           and then (I = Interior'First
                     or else not Is_Ident_Char (Interior (I - 1)))
         then
            declare
               J : Natural := I + 4;
            begin
               while J <= Interior'Last and then Interior (J) = ' ' loop
                  J := J + 1;
                  pragma Loop_Invariant (J in Interior'First .. Interior'Last + 1);
               end loop;

               if J <= Interior'Last and then Interior (J) = '=' then
                  J := J + 1;
                  while J <= Interior'Last and then Interior (J) = ' ' loop
                     J := J + 1;
                     pragma Loop_Invariant (J in Interior'First .. Interior'Last + 1);
                  end loop;

                  if J <= Interior'Last
                    and then (Interior (J) = '"' or else Interior (J) = ''')
                  then
                     declare
                        Quote : constant Character := Interior (J);
                        K     : Natural := J + 1;
                     begin
                        while K <= Interior'Last
                          and then Interior (K) /= Quote
                        loop
                           K := K + 1;
                           pragma Loop_Invariant (K in J + 1 .. Interior'Last + 1);
                        end loop;

                        if K <= Interior'Last then
                           return Interior (J + 1 .. K - 1);
                        end if;
                     end;
                  end if;
               end if;
            end;
         end if;

         pragma Loop_Invariant (True);
      end loop;

      return "";
   end Find_Href_Raw;

   -- Builds the sanitized opening <a> tag: keeps href only when a
   -- well-formed quoted value is present AND its scheme passes
   -- Stabbypossum_String_Helpers.Is_Safe_Href_Scheme (http, https, or no
   -- scheme at all); every other attribute -- class, target, rel, on*,
   -- style, an unsafe-scheme href -- is dropped.
   function A_Open_Tag (Interior : String) return String
     with
       Global => null,
       Pre  =>
         Interior'Length <= Max_Sanitize_Input_Length
         and then Interior'Last <= Natural'Last - 4096,
       Post => A_Open_Tag'Result'Length <= 11 + Interior'Length * 5
   is
      Raw : constant String := Find_Href_Raw (Interior);
   begin
      if Raw'Length = 0
        or else not Stabbypossum_String_Helpers.Is_Safe_Href_Scheme (Raw)
      then
         return "<a>";
      end if;

      return
        "<a href=""" & Stabbypossum_Escaping_Helpers.Protect_Tag_Chars (Raw)
        & """>";
   end A_Open_Tag;

   function Sanitize_Content (Value : String) return String is
      Bound  : constant Natural := Value'Length * 20 + 256;
      Result : String (1 .. Bound) := [others => ' '];
      Last   : Natural := 0;
      Pos    : Positive;
   begin
      if Value'Length = 0 then
         return "";
      end if;

      Pos := Value'First;

      while Pos <= Value'Last loop
         pragma Loop_Invariant (Pos in Value'First .. Value'Last + 1);
         pragma Loop_Invariant (Last <= (Pos - Value'First) * 20 + 256);
         pragma Loop_Invariant (Last <= Bound);

         if Value (Pos) /= '<' then
            Last := Last + 1;
            Result (Last) := Value (Pos);
            Pos := Pos + 1;

         else
            declare
               Closing : constant Boolean :=
                 Pos < Value'Last and then Value (Pos + 1) = '/';
               Name_Start : constant Positive :=
                 (if Closing then Pos + 2 else Pos + 1);
            begin
               if Name_Start > Value'Last
                 or else not Is_Tag_Name_Start (Value (Name_Start))
               then
                  declare
                     Lt : constant String := "&lt;";
                  begin
                     Result (Last + 1 .. Last + Lt'Length) := Lt;
                     Last := Last + Lt'Length;
                  end;
                  Pos := Pos + 1;

               else
                  declare
                     Name_End : Positive := Name_Start;
                  begin
                     while Name_End < Value'Last
                       and then Is_Tag_Name_Char (Value (Name_End + 1))
                       and then Name_End - Name_Start < Max_Tag_Name_Length
                     loop
                        Name_End := Name_End + 1;
                        pragma Loop_Invariant
                          (Name_End in Name_Start .. Value'Last);
                     end loop;

                     declare
                        Tag_Close : constant Natural :=
                          Find_Tag_End (Value, Name_End + 1);
                     begin
                        if Tag_Close = 0 then
                           declare
                              Lt : constant String := "&lt;";
                           begin
                              Result (Last + 1 .. Last + Lt'Length) := Lt;
                              Last := Last + Lt'Length;
                           end;
                           Pos := Pos + 1;

                        else
                           declare
                              Kind : constant Tag_Kind :=
                                Classify_Tag_Name
                                  (Value (Name_Start .. Name_End));
                           begin
                              if Kind = Tag_None then
                                 null;
                              elsif Closing then
                                 declare
                                    Literal : constant String :=
                                      Close_Tag_Literal (Kind);
                                 begin
                                    Result
                                      (Last + 1 .. Last + Literal'Length) :=
                                      Literal;
                                    Last := Last + Literal'Length;
                                 end;
                              elsif Kind = Tag_A then
                                 declare
                                    Literal : constant String :=
                                      A_Open_Tag
                                        (Value (Name_End + 1 .. Tag_Close - 1));
                                 begin
                                    Result
                                      (Last + 1 .. Last + Literal'Length) :=
                                      Literal;
                                    Last := Last + Literal'Length;
                                 end;
                              else
                                 declare
                                    Literal : constant String :=
                                      Open_Tag_Literal (Kind);
                                 begin
                                    Result
                                      (Last + 1 .. Last + Literal'Length) :=
                                      Literal;
                                    Last := Last + Literal'Length;
                                 end;
                              end if;
                           end;
                           Pos := Tag_Close + 1;
                        end if;
                     end;
                  end;
               end if;
            end;
         end if;
      end loop;

      return Result (1 .. Last);
   end Sanitize_Content;

end Stabbypossum_Html_Sanitizer_Helpers;
