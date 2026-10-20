package body Stabbypossum_Cookie_Helpers
  with SPARK_Mode
is

   function Find_Semicolon (S : String) return Natural
     with
       Global => null,
       Post =>
         (if Find_Semicolon'Result /= 0 then
            Find_Semicolon'Result in S'Range
            and then S (Find_Semicolon'Result) = ';')
   is
   begin
      for I in S'Range loop
         if S (I) = ';' then
            return I;
         end if;

         pragma Loop_Invariant
           (for all Seen in S'First .. I => S (Seen) /= ';');
      end loop;

      return 0;
   end Find_Semicolon;

   function Trim_Spaces (S : String) return String
     with
       Global => null,
       Pre  => S'Last <= Max_Cookie_Header_Length,
       Post =>
         Trim_Spaces'Result'Length <= S'Length
         and then (if S'Length = 0 then Trim_Spaces'Result'Length = 0)
         and then
           (if S'Length > 0 then Trim_Spaces'Result'Last <= S'Last)
   is
   begin
      if S'Length = 0 then
         return "";
      end if;

      declare
         First : Natural := S'First;
         Last  : Natural := S'Last;
      begin
         while First <= Last and then S (First) = ' ' loop
            First := First + 1;
            pragma Loop_Invariant (First in S'First .. S'Last + 1);
         end loop;

         while Last >= First and then S (Last) = ' ' loop
            Last := Last - 1;
            pragma Loop_Invariant (Last in S'First - 1 .. S'Last);
         end loop;

         if Last < First then
            return "";
         end if;

         return S (First .. Last);
      end;
   end Trim_Spaces;

   function Cookie_Value (Header, Name : String) return String is
      Cursor : Positive := Header'First;
   begin
      if Header'Length = 0 then
         return "";
      end if;

      while Cursor <= Header'Last loop
         pragma Loop_Invariant (Cursor in Header'First .. Header'Last);

         declare
            Separator : constant Natural :=
              Find_Semicolon (Header (Cursor .. Header'Last));
            Segment_Last : constant Natural :=
              (if Separator = 0 then Header'Last else Separator - 1);
            Item   : constant String :=
              Trim_Spaces (Header (Cursor .. Segment_Last));
            Prefix : constant String := Name & "=";
         begin
            if Item'Length >= Prefix'Length
              and then Item (Item'First .. Item'First + Prefix'Length - 1) =
                Prefix
            then
               if Item'Length = Prefix'Length then
                  return "";
               end if;

               return Item (Item'First + Prefix'Length .. Item'Last);
            end if;

            exit when Separator = 0;
            Cursor := Separator + 1;
         end;
      end loop;

      return "";
   end Cookie_Value;

end Stabbypossum_Cookie_Helpers;
