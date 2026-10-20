package body Stabbypossum_Webfinger_Alias_Helpers
  with SPARK_Mode
is
   function Prefix_Length (Value : String) return Natural
     with
       Global => null,
       Pre    => Value'First = 1 and then Value'Length <= Max_Alias_Length,
       Post   => Prefix_Length'Result in 0 | 1 | 5;

   function Prefix_Length (Value : String) return Natural is
   begin
      if Value'Length >= 5 and then Value (1 .. 5) = "acct:" then
         return 5;
      elsif Value'Length > 0 and then Value (1) = '@' then
         return 1;
      end if;
      return 0;
   end Prefix_Length;

   function Separator (Value : String) return Natural
     with
       Global => null,
       Pre    => Value'First = 1 and then Value'Length <= Max_Alias_Length,
       Post   =>
         Separator'Result = 0
         or else Separator'Result in Value'Range;

   function Separator (Value : String) return Natural is
      Start : constant Natural := 1 + Prefix_Length (Value);
   begin
      if Value'Length = 0 or else Start > Value'Last then
         return 0;
      end if;

      for Index in Start .. Value'Last loop
         if Value (Index) = '@' then
            return Index;
         end if;

         pragma Loop_Invariant
           (for all Seen in Start .. Index => Value (Seen) /= '@');
      end loop;
      return 0;
   end Separator;

   function UID_Character (Ch : Character) return Boolean is
     (Ch in 'a' .. 'z'
      or else Ch in 'A' .. 'Z'
      or else Ch in '0' .. '9'
      or else Ch in '_' | '-' | '.' | '+');

   function Host_Character (Ch : Character) return Boolean is
     (Ch in 'a' .. 'z'
      or else Ch in 'A' .. 'Z'
      or else Ch in '0' .. '9'
      or else Ch in '-' | '.');

   function Valid (Value : String) return Boolean is
   begin
      if Value'Length = 0 or else Value'Length > Max_Alias_Length then
         return False;
      end if;

      declare
         Rebased : constant String (1 .. Value'Length) := Value;
         Prefix  : constant Natural := Prefix_Length (Rebased);
         Split   : constant Natural := Separator (Rebased);
         Start   : constant Positive := 1 + Prefix;
      begin
         if Split = 0
           or else Split = Start
           or else Split = Rebased'Last
         then
            return False;
         end if;

         for Index in Start .. Split - 1 loop
            if not UID_Character (Rebased (Index)) then
               return False;
            end if;
         end loop;

         if Rebased (Split + 1) = '.'
           or else Rebased (Split + 1) = '-'
           or else Rebased (Rebased'Last) = '.'
           or else Rebased (Rebased'Last) = '-'
         then
            return False;
         end if;

         for Index in Split + 1 .. Rebased'Last loop
            if not Host_Character (Rebased (Index))
              or else (Index < Rebased'Last
                       and then Rebased (Index) = '.'
                       and then Rebased (Index + 1) = '.')
              or else (Index < Rebased'Last
                       and then Rebased (Index) = '-'
                       and then Rebased (Index + 1) = '.')
              or else (Index > Split + 1
                       and then Rebased (Index) = '-'
                       and then Rebased (Index - 1) = '.')
            then
               return False;
            end if;
         end loop;

         return True;
      end;
   end Valid;

   function UID (Value : String) return String is
      Rebased : constant String (1 .. Value'Length) := Value;
      First   : constant Positive := 1 + Prefix_Length (Rebased);
      Split   : constant Natural := Separator (Rebased);
   begin
      if Split = 0 or else Split <= First then
         return "";
      end if;
      return Rebased (First .. Split - 1);
   end UID;

   function Host (Value : String) return String is
      Rebased : constant String (1 .. Value'Length) := Value;
      Split   : constant Natural := Separator (Rebased);
   begin
      if Split = 0 or else Split >= Rebased'Last then
         return "";
      end if;
      return Rebased (Split + 1 .. Rebased'Last);
   end Host;

   function Normalize (Value : String) return String is
      Rebased : constant String (1 .. Value'Length) := Value;
      Prefix  : constant Natural := Prefix_Length (Rebased);
      Split   : constant Natural := Separator (Rebased);
   begin
      if Split = 0 or else Prefix >= Value'Length then
         return "";
      end if;

      declare
         Result : String (1 .. Value'Length - Prefix);
      begin
         for Index in Result'Range loop
            declare
               Source : constant Positive := Index + Prefix;
               Ch     : constant Character := Rebased (Source);
            begin
               if Source > Split and then Ch in 'A' .. 'Z' then
                  Result (Index) := Character'Val
                    (Character'Pos (Ch) - Character'Pos ('A')
                     + Character'Pos ('a'));
               else
                  Result (Index) := Ch;
               end if;
            end;
         end loop;
         return Result;
      end;
   end Normalize;

   function Can_Add (Current_Count : Natural) return Boolean is
     (Current_Count < Max_Aliases);
end Stabbypossum_Webfinger_Alias_Helpers;
