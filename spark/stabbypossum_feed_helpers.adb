package body Stabbypossum_Feed_Helpers
  with SPARK_Mode
is
   function Can_Subscribe (Current_Count : Natural) return Boolean is
   begin
      return Current_Count < Max_Subscriptions;
   end Can_Subscribe;

   function Select_Subtitle
     (Has_Summary : Boolean;
      Has_Content : Boolean) return Subtitle_Source
   is
   begin
      if Has_Summary then
         return Complete_Summary;
      elsif Has_Content then
         return Content_Preview;
      else
         return No_Subtitle;
      end if;
   end Select_Subtitle;

   function Is_Importable
     (Has_Title   : Boolean;
      Has_URL     : Boolean;
      Has_Summary : Boolean;
      Has_Content : Boolean) return Boolean
   is
   begin
      return Has_Title
        and then Has_URL
        and then (Has_Summary or else Has_Content);
   end Is_Importable;

   function Is_Separator (Value : Character) return Boolean is
     (Value = ' '
      or else Value = ASCII.HT
      or else Value = ASCII.LF
      or else Value = ASCII.CR
      or else Value = ASCII.VT
      or else Value = ASCII.FF);

   function Word_Preview_Length
     (Source     : String;
      Word_Limit : Positive := Fallback_Word_Limit) return Natural
   is
      Offset        : Natural := 0;
      Words         : Natural := 0;
      Inside_Word   : Boolean := False;
      Last_Word_End : Natural := 0;
   begin
      while Offset < Source'Length loop
         declare
            Position : constant Positive := Source'First + Offset;
         begin
            if Is_Separator (Source (Position)) then
               if Inside_Word then
                  Last_Word_End := Offset;
                  Inside_Word := False;

                  if Words = Word_Limit then
                     return Last_Word_End;
                  end if;
               end if;
            elsif not Inside_Word then
               if Words = Word_Limit then
                  return Last_Word_End;
               end if;

               Words := Words + 1;
               Inside_Word := True;
            end if;

            Offset := Offset + 1;
         end;

         pragma Loop_Invariant (Offset <= Source'Length);
         pragma Loop_Invariant (Words <= Word_Limit);
         pragma Loop_Invariant (Last_Word_End <= Offset);
      end loop;

      return Source'Length;
   end Word_Preview_Length;

   function Imported_Content_Warning (NSFW : Boolean) return String is
   begin
      return (if NSFW then "NSFW" else "");
   end Imported_Content_Warning;
end Stabbypossum_Feed_Helpers;
