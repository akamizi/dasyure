with Dasyure_Escaping_Helpers;

package body Dasyure_Forum_Helpers
  with SPARK_Mode
is
   --  What is kept of a line, its entities not read yet: many times what a
   --  title takes.
   Max_Raw : constant := 4_096;

   Ellipsis : constant String (1 .. 3) :=
     Character'Val (16#E2#) & Character'Val (16#80#) & Character'Val (16#A6#);

   subtype Continuation is Character
     range Character'Val (16#80#) .. Character'Val (16#BF#);

   function Is_Blank (C : Character) return Boolean is
     (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);

   --  Text with each run of blanks made one space, none at the ends, and
   --  cut between two letters when it is too long; "" when it is blank.
   function Tidy (Text : String) return String
   with
     Pre  => Text'Length <= Max_Raw,
     Post => Tidy'Result'Length <= Max_Title + 3
   is
      Result : String (1 .. Max_Title) := (others => ' ');
      Last   : Natural range 0 .. Max_Title := 0;
      Gap    : Boolean := False;
      K      : Natural := 0;
   begin
      while K < Text'Length loop
         pragma Loop_Invariant (K < Text'Length);
         pragma Loop_Variant (Increases => K);
         declare
            C : constant Character := Text (Text'First + K);
         begin
            if Is_Blank (C) then
               Gap := True;
               K := K + 1;
            elsif C = Character'Val (16#C2#)
              and then K + 1 < Text'Length
              and then Text (Text'First + K + 1) = Character'Val (16#A0#)
            then
               --  A no-break space.
               Gap := True;
               K := K + 2;
            elsif Last + (if Gap and then Last > 0 then 2 else 1) > Max_Title
            then
               if C in Continuation and then not Gap then
                  --  Not half a letter.
                  while Last > 0 and then Result (Last) in Continuation loop
                     pragma Loop_Variant (Decreases => Last);
                     Last := Last - 1;
                  end loop;
                  if Last > 0 then
                     Last := Last - 1;
                  end if;
               end if;
               return Result (1 .. Last) & Ellipsis;
            else
               if Gap and then Last > 0 then
                  Last := Last + 1;
                  Result (Last) := ' ';
               end if;
               Gap := False;
               Last := Last + 1;
               Result (Last) := C;
               K := K + 1;
            end if;
         end;
      end loop;
      return Result (1 .. Last);
   end Tidy;

   function Lower (C : Character) return Character is
     (if C in 'A' .. 'Z'
      then Character'Val (Character'Pos (C) + 32) else C);

   --  Whether a tag, given by its first letters, ends a line: <br>, and
   --  the end of a paragraph, a heading, a list's item or a block.
   subtype Tag_Start is String (1 .. 3);
   function Ends_Line (Tag : Tag_Start) return Boolean is
     (Tag = "br " or else Tag = "br/" or else Tag = "/p "
      or else Tag = "/li" or else Tag = "/di"
      or else (Tag (1 .. 2) = "/h" and then Tag (3) in '1' .. '6'));

   function First_Line (HTML : String) return String
   with Post => First_Line'Result'Length <= Max_Title + 3
   is
      Line   : String (1 .. Max_Raw) := (others => ' ');
      Last   : Natural range 0 .. Max_Raw := 0;
      Tag    : Tag_Start := (others => ' ');
      Length : Natural range 0 .. 3 := 0;
      In_Tag : Boolean := False;

      function Text return String is
        (Tidy (Dasyure_Escaping_Helpers.Decode_HTML_Entities
                 (Line (1 .. Last))))
      with Post => Text'Result'Length <= Max_Title + 3;
   begin
      for C of HTML loop
         if In_Tag then
            if C = '>' then
               In_Tag := False;
               if Ends_Line (Tag) then
                  declare
                     Found : constant String := Text;
                  begin
                     if Found'Length > 0 then
                        return Found;
                     end if;
                  end;
                  Last := 0;
               end if;
            elsif Length < 3 then
               Length := Length + 1;
               Tag (Length) := (if Is_Blank (C) then ' ' else Lower (C));
            end if;
         elsif C = '<' then
            In_Tag := True;
            Tag := (others => ' ');
            Length := 0;
         elsif Last < Max_Raw and then (Last > 0 or else not Is_Blank (C))
         then
            Last := Last + 1;
            Line (Last) := C;
         end if;
      end loop;
      return Text;
   end First_Line;

   function Title_Of
     (Warning, HTML : String; Media : Media_Kind) return String
   is
      Said : constant String :=
        Tidy (if Warning'Length <= Max_Raw then Warning
              else Warning (Warning'First .. Warning'First + (Max_Raw - 1)));
   begin
      if Said'Length > 0 then
         return Said;
      end if;
      declare
         Line : constant String := First_Line (HTML);
      begin
         return
           (if Line'Length > 0 then Line
            else (case Media is
                     when None  => "Post",
                     when Image => "Image",
                     when Video => "Video",
                     when Audio => "Audio",
                     when Poll  => "Poll"));
      end;
   end Title_Of;
end Dasyure_Forum_Helpers;
