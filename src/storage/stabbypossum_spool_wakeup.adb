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

   function Until_Due
     (Next_Due_Us : Stabbypossum_Spool_Helpers.V2_Timestamp;
      Now_Us      : Stabbypossum_Spool_Helpers.V2_Timestamp) return Duration
   is
   begin
      if Next_Due_Us = 0 or else Next_Due_Us - Now_Us >= 60_000_000 then
         return Rescan;
      elsif Next_Due_Us <= Now_Us then
         return 0.0;
      end if;
      return Duration (Next_Due_Us - Now_Us) / 1_000_000;
   end Until_Due;

end Stabbypossum_Spool_Wakeup;
