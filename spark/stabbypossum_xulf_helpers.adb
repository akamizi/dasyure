with Stabbypossum_JSON_Helpers;

package body Stabbypossum_XULF_Helpers
  with SPARK_Mode
is
   function Field (Name, Value : String) return String is
   begin
      return ","
        & Stabbypossum_JSON_Helpers.JSON_String (Name)
        & ":"
        & Stabbypossum_JSON_Helpers.JSON_String (Value);
   end Field;

   function Field (Name : String; Value : Integer) return String is
   begin
      return ","
        & Stabbypossum_JSON_Helpers.JSON_String (Name)
        & ":"
        & Integer'Image (Value);
   end Field;

   function Masked (Value : String) return String is
      pragma Unreferenced (Value);
   begin
      return "********";
   end Masked;

   function Has_Field (Extra, Name : String) return Boolean is
   begin
      if Extra = "" or else Name = "" then
         return False;
      end if;

      declare
         subtype Extra_String is String (1 .. Extra'Length);
         E : constant Extra_String := Extra;
         Pattern : constant String := """" & Name & """:";
         Last_Start : Natural;
      begin
         if Pattern'Length > E'Length then
            return False;
         end if;

         Last_Start := E'Length - Pattern'Length + 1;

         for Pos in 1 .. Last_Start loop
            if E (Pos .. Pos + Pattern'Length - 1) = Pattern then
               return True;
            end if;
         end loop;

         return False;
      end;
   end Has_Field;

   function Has_All_Fields (Extra, Required : String) return Boolean is
   begin
      if Required = "" then
         return False;
      end if;

      declare
         subtype Required_String is String (1 .. Required'Length);
         R : constant Required_String := Required;
         Start : Positive := 1;
         Stop  : Natural;
      begin
         while Start <= R'Last loop
            pragma Loop_Invariant (Start <= R'Last);

            while Start <= R'Last
              and then (R (Start) = ','
                        or else R (Start) = ' '
                        or else R (Start) = ASCII.HT
                        or else R (Start) = ASCII.LF
                        or else R (Start) = ASCII.CR)
            loop
               pragma Loop_Invariant (Start <= R'Last);
               if Start = R'Last then
                  return True;
               end if;
               Start := Start + 1;
            end loop;

            Stop := Start;
            while Stop <= R'Last
              and then R (Stop) /= ','
              and then R (Stop) /= ' '
              and then R (Stop) /= ASCII.HT
              and then R (Stop) /= ASCII.LF
              and then R (Stop) /= ASCII.CR
            loop
               pragma Loop_Invariant (Stop in Start .. R'Last);
               if Stop = R'Last then
                  exit;
               end if;
               Stop := Stop + 1;
            end loop;

            if R (Stop) = ','
              or else R (Stop) = ' '
              or else R (Stop) = ASCII.HT
              or else R (Stop) = ASCII.LF
              or else R (Stop) = ASCII.CR
            then
               if Stop = Start or else Stop - Start > 8_192 then
                  return False;
               end if;

               if not Has_Field (Extra, R (Start .. Stop - 1)) then
                  return False;
               end if;

               if Stop = R'Last then
                  return True;
               end if;
               Start := Stop + 1;
            else
               if Stop < Start or else Stop - Start + 1 > 8_192 then
                  return False;
               end if;

               if not Has_Field (Extra, R (Start .. Stop)) then
                  return False;
               end if;

               return True;
            end if;
         end loop;

         return True;
      end;
   end Has_All_Fields;

   function XULF_Line
     (Level     : String;
      Timestamp : String;
      Context   : String;
      Info      : String;
      Reason    : String;
      Path      : String;
      Line      : Natural;
      Extra     : String := "") return String
   is
   begin
      return
        "{""format"":""XULF"","
        & """version"":1,"
        & """timestamp"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Timestamp)
        & ",""level"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Level)
        & ",""context"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Context)
        & ",""info"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Info)
        & ",""reason"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Reason)
        & ",""path"":"
        & Stabbypossum_JSON_Helpers.JSON_String (Path)
        & ",""line"":"
        & Natural'Image (Line)
        & Extra
        & "}";
   end XULF_Line;
end Stabbypossum_XULF_Helpers;
