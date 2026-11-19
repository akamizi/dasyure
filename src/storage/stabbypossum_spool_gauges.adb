with Ada.Characters.Handling;

package body Stabbypossum_Spool_Gauges is

   function Name (Which : Gauge) return String is
   begin
      case Which is
         when G_Journal => return "journal";
         when others =>
            return Stabbypossum_Spool_Helpers.V2_State_Directory_Name
              (Stabbypossum_Spool_Helpers.V2_Worker_Folder'Val
                 (Gauge'Pos (Which)));
      end case;
   end Name;

   function Operation_Name (Op : Operation) return String is
      Image : String := Ada.Characters.Handling.To_Lower
        (Operation'Image (Op));
   begin
      for Ch of Image loop
         if Ch = '_' then
            Ch := '-';
         end if;
      end loop;
      return Image (Image'First + 3 .. Image'Last);
   end Operation_Name;

   procedure Set_Backlog (Which : Gauge; Value : Natural) is
   begin
      Backlogs (Which) := Value;
   end Set_Backlog;

   procedure Advance (Which : Gauge) is
      Seen : constant Count := Progresses (Which);
   begin
      --  One writer: read, add, write is not a race.
      Progresses (Which) := Seen + 1;
   end Advance;

   procedure Doing (Which : Gauge; Op : Operation) is
   begin
      Operations (Which) := Op;
   end Doing;

   function Backlog (Which : Gauge) return Natural is (Backlogs (Which));
   function Progress (Which : Gauge) return Count is (Progresses (Which));
   function Current (Which : Gauge) return Operation is (Operations (Which));

end Stabbypossum_Spool_Gauges;
