with Ada.Strings.Unbounded;
with Interfaces.C;
with Interfaces.C.Strings;

package body Stabbypossum_Markdown_Render is

   use Ada.Strings.Unbounded;
   use type Interfaces.C.Strings.chars_ptr;

   function C_Render
     (Text   : Interfaces.C.Strings.chars_ptr;
      Length : Interfaces.C.size_t) return Interfaces.C.Strings.chars_ptr
     with Import => True, Convention => C,
          External_Name => "stabbypossum_markdown_to_html";

   procedure C_Free (HTML : Interfaces.C.Strings.chars_ptr)
     with Import => True, Convention => C,
          External_Name => "stabbypossum_markdown_free";

   function HTML_Escape (Value : String) return String is
      Output : Unbounded_String;
   begin
      for Ch of Value loop
         case Ch is
            when '&' =>
               Append (Output, "&amp;");
            when '<' =>
               Append (Output, "&lt;");
            when '>' =>
               Append (Output, "&gt;");
            when '"' =>
               Append (Output, "&quot;");
            when others =>
               Append (Output, Ch);
         end case;
      end loop;

      return To_String (Output);
   end HTML_Escape;
   function Void_Tag_Line (Line : String) return Boolean is
      First : Natural := Line'First;
      Last  : Natural := Line'Last;
   begin
      while First <= Last
        and then (Line (First) = ' ' or else Line (First) = ASCII.HT)
      loop
         First := First + 1;
      end loop;

      while Last >= First
        and then (Line (Last) = ' ' or else Line (Last) = ASCII.HT
                  or else Line (Last) = ASCII.CR)
      loop
         Last := Last - 1;
      end loop;

      if Last < First
        or else Last - First + 1 not in 4 .. 6
        or else Line (First) /= '<'
        or else Line (Last) /= '>'
      then
         return False;
      end if;

      declare
         Inner : constant String := Line (First + 1 .. Last - 1);
         Name  : constant String := Inner (Inner'First .. Inner'First + 1);
         Tail  : constant String :=
           (if Inner'Length > 2 then Inner (Inner'First + 2 .. Inner'Last)
            else "");
      begin
         if Name /= "br" and then Name /= "BR"
           and then Name /= "hr" and then Name /= "HR"
         then
            return False;
         end if;

         --  What may follow the name: nothing, "/", or " /".
         return Tail = "" or else Tail = "/" or else Tail = " /";
      end;
   end Void_Tag_Line;
   function Blocks_Closed (Markdown : String) return String is
      Output : Unbounded_String;
      Start  : Positive := Markdown'First;
   begin
      for Index in Markdown'Range loop
         if Markdown (Index) = ASCII.LF then
            declare
               Line : constant String :=
                 (if Index > Start then Markdown (Start .. Index - 1)
                  else "");
               --  A tag with a blank line already under it needs no help.
               Next_Is_Text : Boolean := False;
            begin
               for Ahead in Index + 1 .. Markdown'Last loop
                  exit when Markdown (Ahead) = ASCII.LF;
                  if Markdown (Ahead) /= ' '
                    and then Markdown (Ahead) /= ASCII.HT
                    and then Markdown (Ahead) /= ASCII.CR
                  then
                     Next_Is_Text := True;
                     exit;
                  end if;
               end loop;

               Append (Output, Line);
               Append (Output, ASCII.LF);

               if Next_Is_Text and then Void_Tag_Line (Line) then
                  Append (Output, ASCII.LF);
               end if;
            end;

            Start := Index + 1;
         end if;
      end loop;

      if Start <= Markdown'Last then
         Append (Output, Markdown (Start .. Markdown'Last));
      end if;

      return To_String (Output);
   end Blocks_Closed;
   function To_HTML (Markdown : String) return String is
      Source : constant String := Blocks_Closed (Markdown);
      Text   : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.New_String (Source);
      Result : Interfaces.C.Strings.chars_ptr :=
        Interfaces.C.Strings.Null_Ptr;
   begin
      if Markdown'Length = 0 then
         Interfaces.C.Strings.Free (Text);
         return "";
      end if;

      Result := C_Render (Text, Interfaces.C.size_t (Source'Length));
      Interfaces.C.Strings.Free (Text);

      if Result = Interfaces.C.Strings.Null_Ptr then
         --  The renderer failed, which must not mean an empty post:
         --  the source is worth more than nothing, so it is shown as
         --  the text it is.
         return "<pre>" & HTML_Escape (Markdown) & "</pre>";
      end if;

      declare
         HTML : constant String := Interfaces.C.Strings.Value (Result);
      begin
         C_Free (Result);
         Result := Interfaces.C.Strings.Null_Ptr;
         return HTML;
      end;
   exception
      when others =>
         if Text /= Interfaces.C.Strings.Null_Ptr then
            Interfaces.C.Strings.Free (Text);
         end if;
         --  Copying the rendered page can fail, and cmark's buffer is
         --  still ours then.
         if Result /= Interfaces.C.Strings.Null_Ptr then
            C_Free (Result);
         end if;

         return "<pre>" & HTML_Escape (Markdown) & "</pre>";
   end To_HTML;

end Stabbypossum_Markdown_Render;
