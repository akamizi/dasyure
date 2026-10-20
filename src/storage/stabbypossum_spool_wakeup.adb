package body Stabbypossum_Spool_Wakeup is

   protected type Gate is
      procedure Signal;
      entry Wait;
   private
      Pending : Boolean := False;
   end Gate;

   protected body Gate is
      procedure Signal is
      begin
         Pending := True;
      end Signal;

      entry Wait when Pending is
      begin
         Pending := False;
      end Wait;
   end Gate;

   Gates : array (Stage) of Gate;

   procedure Signal (Which : Stage) is
   begin
      Gates (Which).Signal;
   end Signal;

   procedure Wait (Which : Stage; Timeout : Duration) is
   begin
      select
         Gates (Which).Wait;
      or
         delay Timeout;
      end select;
   end Wait;

end Stabbypossum_Spool_Wakeup;
