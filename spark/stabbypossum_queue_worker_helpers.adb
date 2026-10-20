package body Stabbypossum_Queue_Worker_Helpers
  with SPARK_Mode
is
   function Parent_Identity
     (Logical_ID, Physical_ID : String) return String
   is
   begin
      return (if Logical_ID'Length > 0 then Logical_ID else Physical_ID);
   end Parent_Identity;

   function Decide_Scheduled_Content
     (Has_Object_ID    : Boolean;
      Schedule_State  : Stabbypossum_FS_Helpers.Path_Probe_Status;
      Canonical_Read  : Boolean;
      Owned_Status    : Boolean) return Scheduled_Content_Action
   is
   begin
      if not Has_Object_ID then
         return Reject_Scheduled_Content;
      elsif Schedule_State = Stabbypossum_FS_Helpers.Probe_Missing then
         return Acknowledge_Cancelled_Content;
      elsif Schedule_State = Stabbypossum_FS_Helpers.Probe_Indeterminate
        or else not Canonical_Read
      then
         return Retry_Scheduled_Content;
      elsif not Owned_Status then
         return Reject_Scheduled_Content;
      else
         return Deliver_Scheduled_Content;
      end if;
   end Decide_Scheduled_Content;

   function Decide_Cycle (Processed_Count : Natural)
     return Worker_Cycle_Decision
   is
   begin
      if Processed_Count = 0 then
         return
           (Action        => Sleep_Idle,
            Sleep_Seconds => Worker_Idle_Sleep_Seconds);
      end if;

      return (Action => Continue_Work, Sleep_Seconds => 0);
   end Decide_Cycle;

   function Should_Sleep (Decision : Worker_Cycle_Decision) return Boolean
   is
   begin
      return Decision.Action = Sleep_Idle;
   end Should_Sleep;

   function Fibonacci_Retry_Multiplier
     (Retry_Count : Natural) return Natural
   is
      Prev : Natural := 1;
      Curr : Natural := 1;
      Next : Natural;
   begin
      if Retry_Count = 0 then
         return 0;
      elsif Retry_Count <= 2 then
         return 1;
      end if;

      for Attempt in 3 .. Retry_Count loop

         if Curr > Natural'Last - Prev then
            return Natural'Last;
         end if;

         Next := Prev + Curr;
         Prev := Curr;
         Curr := Next;
      end loop;

      return Curr;
   end Fibonacci_Retry_Multiplier;

   function Retry_Delay_Seconds
     (Retries       : Natural;
      Retry_Minutes : Natural) return Natural
   is
      Multiplier : constant Natural :=
        Fibonacci_Retry_Multiplier
          (Natural'Min (Retries, Max_Output_Retry_Count));
      Per_Minute : Natural;
   begin
      if Multiplier = 0 or else Retry_Minutes = 0 then
         return 0;
      end if;

      if Multiplier > Natural'Last / 60 then
         return Natural'Last;
      end if;

      Per_Minute := Multiplier * 60;

      if Retry_Minutes > Natural'Last / Per_Minute then
         return Natural'Last;
      end if;

      return Per_Minute * Retry_Minutes;
   end Retry_Delay_Seconds;

   function Safe_Times_Ten (X : Long_Long_Integer) return Long_Long_Integer
     with
       Global => null,
       Pre  => X >= 0,
       Post => Safe_Times_Ten'Result >= 0
   is
      R : Long_Long_Integer := X;
   begin
      for Step in 1 .. 9 loop
         if R > Long_Long_Integer'Last - X then
            return Long_Long_Integer'Last;
         end if;

         R := R + X;
      end loop;

      return R;
   end Safe_Times_Ten;

   function Is_Queue_File_Due
     (Name        : String;
      Now_Seconds : Long_Long_Integer) return Boolean
   is
      Dot     : Natural := 0;
      Seconds : Long_Long_Integer := 0;
   begin
      for Index in Name'Range loop
         if Name (Index) = '.' then
            Dot := Index;
            exit;
         elsif Name (Index) not in '0' .. '9' then
            return True;
         end if;
      end loop;

      if Dot = 0 then
         return True;
      end if;

      for Index in Name'First .. Dot - 1 loop
         if Name (Index) not in '0' .. '9' then
            return True;
         end if;

         pragma Loop_Invariant (Seconds >= 0);

         declare
            Digit : Long_Long_Integer;
         begin
            case Name (Index) is
               when '0' => Digit := 0;
               when '1' => Digit := 1;
               when '2' => Digit := 2;
               when '3' => Digit := 3;
               when '4' => Digit := 4;
               when '5' => Digit := 5;
               when '6' => Digit := 6;
               when '7' => Digit := 7;
               when '8' => Digit := 8;
               when '9' => Digit := 9;
               when others => Digit := 0;
            end case;

            declare
               Scaled : constant Long_Long_Integer :=
                 Safe_Times_Ten (Seconds);
            begin
               if Scaled > Long_Long_Integer'Last - Digit then
                  return False;
               end if;

               Seconds := Scaled + Digit;
            end;
         end;
      end loop;

      return Seconds <= Now_Seconds;
   end Is_Queue_File_Due;

   function Effective_Output_Retry_Max
     (Configured_Max : Natural) return Natural
   is
   begin
      if Configured_Max <= Max_Output_Retry_Count then
         return Configured_Max;
      end if;

      return Max_Output_Retry_Count;
   end Effective_Output_Retry_Max;

   function Classify_Output_Delivery
     (Status   : Integer;
      No_Retry : Boolean) return Output_Delivery_Result
   is
   begin
      if Status in 200 .. 299 then
         return Output_Delivered;
      elsif No_Retry
        or else Status = 400
        or else Status = 401
        or else Status = 403
        or else Status = 404
        or else Status = 405
        or else Status = 410
        or else Status = 421
        or else Status = 422
        or else Status < 0
      then
         return Output_Permanent_Failure;
      end if;

      return Output_Retryable_Failure;
   end Classify_Output_Delivery;

end Stabbypossum_Queue_Worker_Helpers;
