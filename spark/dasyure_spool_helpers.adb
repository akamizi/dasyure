package body Dasyure_Spool_Helpers
  with SPARK_Mode
is
   type Parsed_Decimal is record
      Valid : Boolean;
      Value : Spool_Number;
   end record;

   Invalid_Decimal : constant Parsed_Decimal :=
     (Valid => False, Value => 0);

   function Parse_Decimal
     (Value : String;
      Limit : Spool_Number) return Parsed_Decimal
     with
       Global => null,
       Post =>
         (if Parse_Decimal'Result.Valid then
            Parse_Decimal'Result.Value <= Limit);

   function Parse_Decimal
     (Value : String;
      Limit : Spool_Number) return Parsed_Decimal
   is
      Result : Spool_Number := 0;
   begin
      if Value'Length = 0 then
         return Invalid_Decimal;
      end if;

      for Ch of Value loop
         if Ch not in '0' .. '9' then
            return Invalid_Decimal;
         end if;

         declare
            Digit : constant Spool_Number :=
              Character'Pos (Ch) - Character'Pos ('0');
         begin
            if Result > Limit / 10
              or else
                (Result = Limit / 10 and then Digit > Limit mod 10)
            then
               return Invalid_Decimal;
            end if;

            Result := Result * 10 + Digit;
         end;

         pragma Loop_Invariant (Result <= Limit);
      end loop;

      return (Valid => True, Value => Result);
   end Parse_Decimal;

   function Decimal_Image
     (Value : Spool_Number;
      Width : Positive) return String
     with
       Global => null,
       Pre => Width in Retry_Field_Width | Decimal_Field_Width,
       Post =>
         Decimal_Image'Result'Length = Width
         and then
           (for all Ch of Decimal_Image'Result => Ch in '0' .. '9');

   function Decimal_Image
     (Value : Spool_Number;
      Width : Positive) return String
   is
      Result : String (1 .. Width) := (others => '0');
      Work   : Spool_Number := Value;
   begin
      for Index in reverse Result'Range loop
         Result (Index) :=
           Character'Val (Character'Pos ('0') + Integer (Work mod 10));
         Work := Work / 10;
         pragma Loop_Invariant
           (for all Written in Index .. Result'Last =>
              Result (Written) in '0' .. '9');
      end loop;

      return Result;
   end Decimal_Image;

   function Valid_Partition_Key (Value : String) return Boolean is
   begin
      return Value'Length in 1 .. Partition_Key_Max;
   end Valid_Partition_Key;

   function Valid_Job_ID (Value : String) return Boolean is
   begin
      return Value'Length = Job_ID_Length
        and then
          (for all Ch of Value =>
             Ch in '0' .. '9' or else Ch in 'a' .. 'f');
   end Valid_Job_ID;

   function Control_Name
     (Due_Seconds   : Spool_Number;
      Enqueue_Order : Spool_Number;
      Retry_Count   : Retry_Number;
      Job_ID        : String) return String
   is
      Result : String (1 .. Control_Name_Length) := [others => '0'];
      Due_Image : constant String :=
        Decimal_Image (Due_Seconds, Decimal_Field_Width);
      Order_Image : constant String :=
        Decimal_Image (Enqueue_Order, Decimal_Field_Width);
      Retry_Image : constant String :=
        Decimal_Image (Spool_Number (Retry_Count), Retry_Field_Width);
   begin
      Result (1 .. 19) := Due_Image;
      Result (20) := '-';
      Result (21 .. 39) := Order_Image;
      Result (40) := '-';
      Result (41 .. 50) := Retry_Image;
      Result (51) := '-';
      Result (52 .. 83) := Job_ID;
      Result (84 .. 88) := ".json";
      return Result;
   end Control_Name;

   function Parse_Control_Name (Name : String) return Control_Metadata is
   begin
      if Name'Length /= Control_Name_Length then
         return Invalid_Control_Metadata;
      end if;

      declare
         First : constant Positive := Name'First;
         Due_Last : constant Positive := First + Decimal_Field_Width - 1;
         Order_First : constant Positive := Due_Last + 2;
         Order_Last : constant Positive :=
           Order_First + Decimal_Field_Width - 1;
         Retry_First : constant Positive := Order_Last + 2;
         Retry_Last : constant Positive := Retry_First + Retry_Field_Width - 1;
         ID_First : constant Positive := Retry_Last + 2;
         ID_Last : constant Positive := ID_First + Job_ID_Length - 1;
         Due : Parsed_Decimal;
         Order : Parsed_Decimal;
         Retry : Parsed_Decimal;
      begin
         if Name (Due_Last + 1) /= '-'
           or else Name (Order_Last + 1) /= '-'
           or else Name (Retry_Last + 1) /= '-'
           or else Name (ID_Last + 1 .. Name'Last) /= ".json"
           or else not Valid_Job_ID (Name (ID_First .. ID_Last))
         then
            return Invalid_Control_Metadata;
         end if;

         Due := Parse_Decimal
           (Name (First .. Due_Last), Spool_Number'Last);
         Order := Parse_Decimal
           (Name (Order_First .. Order_Last), Spool_Number'Last);
         Retry := Parse_Decimal
           (Name (Retry_First .. Retry_Last),
            Spool_Number (Max_Retry_Count));

         if not Due.Valid or else not Order.Valid or else not Retry.Valid then
            return Invalid_Control_Metadata;
         end if;

         return
           (Valid         => True,
            Due_Seconds   => Due.Value,
            Enqueue_Order => Order.Value,
            Retry_Count   => Natural (Retry.Value));
      end;
   end Parse_Control_Name;

   function Job_ID_From_Control_Name (Name : String) return String is
      ID_First : constant Positive :=
        Name'First + Decimal_Field_Width + 1
        + Decimal_Field_Width + 1
        + Retry_Field_Width + 1;
   begin
      return Name (ID_First .. ID_First + Job_ID_Length - 1);
   end Job_ID_From_Control_Name;





   function Decide_Completion
     (Result      : Job_Result;
      Retry_Count : Natural;
      Retry_Max   : Natural;
      Remote      : Boolean := False) return Completion_Decision
   is
   begin
      case Result is
         when Job_Succeeded =>
            return
              (Disposition => Acknowledge,
               Retry_Count => Retry_Count);
         when Permanent_Error =>
            return
              (Disposition => Quarantine_Permanent,
               Retry_Count => Retry_Count);
         when Invalid_Job =>
            return
              (Disposition => Quarantine_Invalid,
               Retry_Count => Retry_Count);
         when Transient_Error =>
            if Retry_Count < Retry_Max then
               return
                 (Disposition => Defer_For_Retry,
                  Retry_Count => Retry_Count + 1);
            elsif Remote
              and then Within_Remote_Retries (Retry_Count, Retry_Max)
            then
               return
                 (Disposition => Defer_For_Remote,
                  Retry_Count => Retry_Count + 1);
            end if;

            return
              (Disposition => Quarantine_Exhausted,
               Retry_Count => Retry_Count);
      end case;
   end Decide_Completion;


   function Earlier_Job
     (Left_Order  : Long_Long_Integer;
      Left_ID     : String;
      Right_Order : Long_Long_Integer;
      Right_ID    : String) return Boolean
   is
   begin
      return Left_Order < Right_Order
        or else
          (Left_Order = Right_Order and then Left_ID < Right_ID);
   end Earlier_Job;

   function Next_Enqueue_Order
     (Observed_Order : Spool_Number;
      Clock_Order    : Spool_Number;
      Previous_Order : Spool_Number) return Order_Reservation
   is
      Highest : Spool_Number := Observed_Order;
   begin
      if Observed_Order = Spool_Number'Last
        or else Clock_Order = Spool_Number'Last
        or else Previous_Order = Spool_Number'Last
      then
         return Invalid_Order_Reservation;
      end if;

      if Clock_Order > Highest then
         Highest := Clock_Order;
      end if;
      if Previous_Order > Highest then
         Highest := Previous_Order;
      end if;

      return (Valid => True, Value => Highest + 1);
   end Next_Enqueue_Order;

   function Legacy_Due_Seconds (Ntid : String) return Control_Metadata is
      Dot : Natural := 0;
   begin
      if Ntid'Length = 0 then
         return Invalid_Control_Metadata;
      end if;

      for Index in Ntid'Range loop
         if Ntid (Index) = '.' then
            Dot := Index;
            exit;
         elsif Ntid (Index) not in '0' .. '9' then
            return Invalid_Control_Metadata;
         end if;
      end loop;

      if Dot = 0 or else Dot = Ntid'First then
         return Invalid_Control_Metadata;
      end if;

      declare
         Parsed : constant Parsed_Decimal :=
           Parse_Decimal
             (Ntid (Ntid'First .. Dot - 1), Spool_Number'Last);
      begin
         if not Parsed.Valid then
            return Invalid_Control_Metadata;
         end if;
         return
           (Valid         => True,
            Due_Seconds   => Parsed.Value,
            Enqueue_Order => 0,
            Retry_Count   => 0);
      end;
   end Legacy_Due_Seconds;

   function V2_Hex_Value (Ch : Character) return Natural
     with
       Global => null,
       Pre => Ch in '0' .. '9' | 'A' .. 'F',
       Post => V2_Hex_Value'Result <= 15
         and then V2_Hex_Value'Result =
           (if Ch in '0' .. '9'
            then Character'Pos (Ch) - Character'Pos ('0')
            else Character'Pos (Ch) - Character'Pos ('A') + 10);

   function V2_Hex_Value (Ch : Character) return Natural is
   begin
      if Ch in '0' .. '9' then
         return Character'Pos (Ch) - Character'Pos ('0');
      end if;
      return Character'Pos (Ch) - Character'Pos ('A') + 10;
   end V2_Hex_Value;

   function V2_Hex_Character (Value : Natural) return Character
     with
       Global => null,
       Pre => Value <= 15,
       Post => V2_Hex_Character'Result in '0' .. '9' | 'A' .. 'F'
         and then V2_Hex_Value (V2_Hex_Character'Result) = Value;

   function V2_Hex_Character (Value : Natural) return Character is
   begin
      if Value <= 9 then
         return Character'Val (Character'Pos ('0') + Value);
      end if;
      return Character'Val (Character'Pos ('A') + Value - 10);
   end V2_Hex_Character;

   function Valid_V2_Queue_ID (Value : String) return Boolean is
     (Value'Length = V2_Queue_ID_Length
      and then
        (for all Index in
           Value'First .. Value'First + V2_Timestamp_Width - 1 =>
             Value (Index) in '0' .. '9')
      and then Value (Value'First + V2_Timestamp_Width) = '-'
      and then
        (for all Index in
           Value'First + V2_Timestamp_Width + 1 .. Value'Last =>
             Value (Index) in '0' .. '9' | 'A' .. 'F'));

   --  The fixed-width positional decoder remains visible to the prover.
   --  Unlike the generic decimal parser, it preserves the exact value.
   function V2_Timestamp_Value (Value : String) return V2_Timestamp is
     (
          Long_Long_Integer
            (Character'Pos (Value (Value'First + 0)) - Character'Pos ('0')) * 10 ** 15
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 1)) - Character'Pos ('0')) * 10 ** 14
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 2)) - Character'Pos ('0')) * 10 ** 13
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 3)) - Character'Pos ('0')) * 10 ** 12
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 4)) - Character'Pos ('0')) * 10 ** 11
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 5)) - Character'Pos ('0')) * 10 ** 10
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 6)) - Character'Pos ('0')) * 10 ** 9
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 7)) - Character'Pos ('0')) * 10 ** 8
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 8)) - Character'Pos ('0')) * 10 ** 7
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 9)) - Character'Pos ('0')) * 10 ** 6
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 10)) - Character'Pos ('0')) * 10 ** 5
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 11)) - Character'Pos ('0')) * 10 ** 4
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 12)) - Character'Pos ('0')) * 10 ** 3
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 13)) - Character'Pos ('0')) * 10 ** 2
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 14)) - Character'Pos ('0')) * 10 ** 1
        + Long_Long_Integer
            (Character'Pos (Value (Value'First + 15)) - Character'Pos ('0')));

   function V2_Sequence_Value (Value : String) return V2_Sequence is
     (V2_Hex_Value (Value (Value'First + 17)) * 256
      + V2_Hex_Value (Value (Value'First + 18)) * 16
      + V2_Hex_Value (Value (Value'First + 19)));

   function Parse_V2_Queue_ID (Value : String) return V2_Queue_ID_Metadata is
     (if not Valid_V2_Queue_ID (Value) then Invalid_V2_Queue_ID_Metadata
      else
        (Valid        => True,
         Timestamp_Us => V2_Timestamp_Value (Value),
         Sequence     => V2_Sequence_Value (Value)));

   function V2_Queue_ID
     (Timestamp_Us : V2_Timestamp;
      Sequence     : V2_Sequence) return V2_Queue_ID_String
   is
      Result : constant V2_Queue_ID_String :=
        [1 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 15) mod 10)),
         2 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 14) mod 10)),
         3 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 13) mod 10)),
         4 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 12) mod 10)),
         5 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 11) mod 10)),
         6 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 10) mod 10)),
         7 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 9) mod 10)),
         8 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 8) mod 10)),
         9 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 7) mod 10)),
         10 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 6) mod 10)),
         11 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 5) mod 10)),
         12 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 4) mod 10)),
         13 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 3) mod 10)),
         14 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 2) mod 10)),
         15 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 1) mod 10)),
         16 => Character'Val
           (Character'Pos ('0') + Integer ((Timestamp_Us / 10 ** 0) mod 10)),
         17 => '-',
         18 => V2_Hex_Character (Sequence / 256),
         19 => V2_Hex_Character ((Sequence / 16) mod 16),
         20 => V2_Hex_Character (Sequence mod 16)];
   begin
      pragma Assert (Valid_V2_Queue_ID (Result));
      --  Expose each decimal carry to the solver. These are proved
      --  arithmetic identities, not assumptions about the codec.
      pragma Assert
        (Timestamp_Us / 10 ** 0 =
           (Timestamp_Us / 10 ** 1) * 10
           + (Timestamp_Us / 10 ** 0) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 1 =
           (Timestamp_Us / 10 ** 2) * 10
           + (Timestamp_Us / 10 ** 1) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 2 =
           (Timestamp_Us / 10 ** 3) * 10
           + (Timestamp_Us / 10 ** 2) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 3 =
           (Timestamp_Us / 10 ** 4) * 10
           + (Timestamp_Us / 10 ** 3) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 4 =
           (Timestamp_Us / 10 ** 5) * 10
           + (Timestamp_Us / 10 ** 4) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 5 =
           (Timestamp_Us / 10 ** 6) * 10
           + (Timestamp_Us / 10 ** 5) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 6 =
           (Timestamp_Us / 10 ** 7) * 10
           + (Timestamp_Us / 10 ** 6) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 7 =
           (Timestamp_Us / 10 ** 8) * 10
           + (Timestamp_Us / 10 ** 7) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 8 =
           (Timestamp_Us / 10 ** 9) * 10
           + (Timestamp_Us / 10 ** 8) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 9 =
           (Timestamp_Us / 10 ** 10) * 10
           + (Timestamp_Us / 10 ** 9) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 10 =
           (Timestamp_Us / 10 ** 11) * 10
           + (Timestamp_Us / 10 ** 10) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 11 =
           (Timestamp_Us / 10 ** 12) * 10
           + (Timestamp_Us / 10 ** 11) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 12 =
           (Timestamp_Us / 10 ** 13) * 10
           + (Timestamp_Us / 10 ** 12) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 13 =
           (Timestamp_Us / 10 ** 14) * 10
           + (Timestamp_Us / 10 ** 13) mod 10);
      pragma Assert
        (Timestamp_Us / 10 ** 14 =
           (Timestamp_Us / 10 ** 15) * 10
           + (Timestamp_Us / 10 ** 14) mod 10);
      pragma Assert (V2_Timestamp_Value (Result) = Timestamp_Us);
      pragma Assert (V2_Sequence_Value (Result) = Sequence);
      return Result;
   end V2_Queue_ID;

   function Reserve_V2_Queue_ID
     (Now_Us            : V2_Timestamp;
      Last_Us           : V2_Timestamp;
      Previous_Sequence : V2_Sequence) return V2_Reservation
   is
   begin
      if Now_Us > Last_Us then
         return
           (Valid           => True,
            Timestamp_Us    => Now_Us,
            Sequence        => 0,
            Logical_Advance => False);
      elsif Previous_Sequence < V2_Sequence_Max then
         return
           (Valid           => True,
            Timestamp_Us    => Last_Us,
            Sequence        => Previous_Sequence + 1,
            Logical_Advance => False);
      elsif Last_Us < V2_Timestamp_Max then
         return
           (Valid           => True,
            Timestamp_Us    => Last_Us + 1,
            Sequence        => 0,
            Logical_Advance => True);
      else
         return Invalid_V2_Reservation;
      end if;
   end Reserve_V2_Queue_ID;

   function V2_ID_Is_Later
     (Left  : V2_Queue_ID_Metadata;
      Right : V2_Queue_ID_Metadata) return Boolean
   is
   begin
      return Left.Valid
        and then
          (not Right.Valid
           or else Left.Timestamp_Us > Right.Timestamp_Us
           or else
             (Left.Timestamp_Us = Right.Timestamp_Us
              and then Left.Sequence > Right.Sequence));
   end V2_ID_Is_Later;

   function V2_Shard
     (Timestamp_Us : V2_Timestamp;
      Sequence     : V2_Sequence) return Character
   is
      Value : constant Natural :=
        Natural (Timestamp_Us mod 16) + Natural (Sequence mod 16);
   begin
      return V2_Hex_Character (Value mod 16);
   end V2_Shard;

   function V2_State_Directory_Name (State : V2_Spool_State) return String is
   begin
      return V2_Layout (State).Name (1 .. V2_Layout (State).Length);
   end V2_State_Directory_Name;

   function V2_State_Shape_Of (State : V2_Spool_State) return V2_State_Shape
   is
   begin
      return V2_Layout (State).Shape;
   end V2_State_Shape_Of;

   function V2_State_Uses_Generation
     (State : V2_Spool_State) return Boolean is
   begin
      pragma Unreferenced (State);
      --  No state parks controls under the owner generation any more.
      return False;
   end V2_State_Uses_Generation;

   function V2_State_Uses_Minute_Bucket
     (State : V2_Spool_State) return Boolean is
   begin
      return V2_Layout (State).Shape = V2_Minute_Bucketed;
   end V2_State_Uses_Minute_Bucket;

   function V2_State_Uses_Month_Bucket
     (State : V2_Spool_State) return Boolean is
   begin
      return V2_Layout (State).Shape = V2_Month_Bucketed;
   end V2_State_Uses_Month_Bucket;

   --  Derived, not written out.  It used to list, by hand, which
   --  destinations each state could reach -- a third statement of the
   --  same table beside the reason it moves for and the place that
   --  reason leads.  Four states were added to the other two and this
   --  one was forgotten, which is what a third copy is for.
   function V2_Legal_Move
     (From_State : V2_Spool_State;
      To_State   : V2_Spool_State) return Boolean
   is
     (for some Reason in V2_Transition_Reason =>
        V2_Can_Leave (From_State, Reason, V2_Lane_Of (To_State))
        and then To_State = V2_Next_State (Reason, V2_Lane_Of (To_State)));

   --  FNV-1a, 32 bits.  Any spread would do; this one is a few lines,
   --  needs no table, and is the same in the smoke test's Python.
   function V2_Lane_Of_Host (Host : String) return V2_Lane is
      type Hash_32 is mod 2 ** 32;
      Hash : Hash_32 := 2_166_136_261;
      Code : Natural;
   begin
      for Ch of Host loop
         Code := Character'Pos (Ch);
         if Ch in 'A' .. 'Z' then
            Code := Code + 32;
         end if;
         Hash := (Hash xor Hash_32 (Code)) * 16_777_619;
      end loop;
      return V2_Lane (Hash mod V2_Lane_Count);
   end V2_Lane_Of_Host;

   --  Expression functions on purpose: SPARK takes the expression as
   --  the contract, which is what lets the predicate below be proved
   --  equal to the two of them together.  Written as ordinary bodies
   --  they are opaque at the point of use, and the equivalence cannot
   --  be shown at all.
   function V2_Next_State
     (Reason : V2_Transition_Reason;
      Lane   : V2_Lane) return V2_Spool_State
   is
     (case Reason is
        --  Everything published lands in tmp and its next state is
        --  validation: the blocks are checked before anything is done
        --  to the payload, so nothing is cleaned that will be thrown
        --  away.
        --  Written here, so already canonical: straight to validation.
        when V2_Publish_Trusted_Ready
           | V2_Publish_Trusted_Scheduled
           | V2_Recover_To_Validation
           --  ingress has one exit and this is it: cleaned or not, the
           --  judgement is not its to make.
           | V2_Sanitize_Validation => V2_Validation,
        when V2_Validate_Passed
           | V2_Rate_Released
           | V2_Recover_To_Ready => V2_Ready,
        when V2_Import_Legacy_Deferred
           | V2_Validate_Scheduled
           | V2_Work_Transient
           | V2_Recover_To_Scheduling => V2_Scheduling,
        --  From another instance, so still raw: cleaned first.
        when V2_Publish_Untrusted
           | V2_Tarpit_Elapsed
           | V2_Recover_To_Ingress => V2_Ingress,
        when V2_Validate_Tarpit
           | V2_Rate_Counted => V2_Tarpit,
        when V2_Tarpit_Revalidate => V2_Validation,
        when V2_Validate_Rate
           | V2_Rate_Wait => V2_Rate,
        when V2_Schedule_Due => V2_Ready,
        --  The door to other servers is the lane the destination
        --  names, and so is its waiting room.
        when V2_Dispatch_Remote
           | V2_Deferred_Due => V2_Egress_Of (Lane),
        when V2_Dispatch_Local
           | V2_Stalled_Due => V2_Local,
        when V2_Dispatch_Audience => V2_Audience_Of (Lane),
        when V2_Delivery_Transient
           | V2_Remote_Work_Transient
           | V2_Lane_Full => V2_Deferred_Of (Lane),
        when V2_Deferred_Work_Due => V2_Ready,
        when V2_Local_Storage_Unavailable => V2_Stalled,
        when V2_Delivery_Sent => V2_Sent,
        when V2_Delivery_Delivered => V2_Delivered,
        when V2_Import_Legacy_Quarantine
           | V2_Validate_Invalid
           | V2_Work_Permanent
           | V2_Work_Exhausted
           | V2_Work_Invalid
           | V2_Startup_Invalid
           | V2_Rate_Refused
           | V2_Audience_Expired
           | V2_Invalid => V2_Terminal);

   function V2_Next_State
     (Reason : V2_Transition_Reason) return V2_Spool_State
   is
     (V2_Next_State (Reason, 0));

   function V2_Can_Leave
     (From_State : V2_Spool_State;
      Reason     : V2_Transition_Reason;
      Lane       : V2_Lane) return Boolean
   is
     (case Reason is
        --  Everything enters through the staging area.
        when V2_Publish_Untrusted
           | V2_Publish_Trusted_Ready
           | V2_Publish_Trusted_Scheduled
           | V2_Import_Legacy_Deferred
           | V2_Import_Legacy_Quarantine
           --  Recovery is an entry, and everything enters from tmp.
           | V2_Recover_To_Ingress
           | V2_Recover_To_Validation
           | V2_Recover_To_Ready
           | V2_Recover_To_Scheduling => From_State = V2_Tmp,
        --  The four timed folders: one promotion each, and that
        --  promotion is the whole of what their job does.
        when V2_Tarpit_Elapsed
           | V2_Tarpit_Revalidate => From_State = V2_Tarpit,
        when V2_Rate_Released
           | V2_Rate_Wait
           | V2_Rate_Refused
           | V2_Rate_Counted => From_State = V2_Rate,
        when V2_Schedule_Due    => From_State = V2_Scheduling,
        --  A lane's room sends a delivery back to that lane's door and
        --  to no other; work goes back to ready, whatever the lane.
        when V2_Deferred_Due => From_State = V2_Deferred_Of (Lane),
        when V2_Deferred_Work_Due => From_State in V2_Deferred_State,
        when V2_Stalled_Due     => From_State = V2_Stalled,
        --  Success leaves by the door it was going out of.
        when V2_Delivery_Sent      =>
          From_State in V2_Egress_State | V2_Audience_State,
        --  local, when a delivery succeeded; ready, when a payload
        --  finished expanding and its children carry what it had.
        when V2_Delivery_Delivered =>
          From_State in V2_Local | V2_Ready,
        --  Not a payload, or not one any more.  Every folder that holds
        --  payloads can say this, and it always leads to terminal: a
        --  judgement may stop a payload, never destroy it.
        when V2_Invalid =>
          From_State in V2_Tmp | V2_Tarpit | V2_Rate | V2_Ingress
                        | V2_Validation
                        | V2_Ready | V2_Scheduling
                        | V2_Egress_State | V2_Local | V2_Audience_State
                        | V2_Deferred_State | V2_Stalled,
        when V2_Sanitize_Validation => From_State = V2_Ingress,
        when V2_Validate_Passed
           | V2_Validate_Scheduled
           | V2_Validate_Tarpit
           | V2_Validate_Rate
           | V2_Validate_Invalid => From_State = V2_Validation,
        --  Routing to a door is not a decision -- the kind of job is in
        --  the envelope from the moment the control is published -- so
        --  it happens at the first move that can afford to make it.
        --  From ingress when the control is already due, so a delivery
        --  costs no rename for being routed; from waiting when its hour
        --  comes, which is the one rename a scheduled control pays; and
        --  from ready, which is how a control published by an older
        --  version finds its door after an upgrade.
        when V2_Dispatch_Remote
           | V2_Dispatch_Local
           | V2_Dispatch_Audience =>
          From_State in V2_Tmp | V2_Ingress | V2_Ready | V2_Scheduling,
        --  Only audience's own doors stop their copies for age.
        when V2_Audience_Expired => From_State in V2_Audience_State,
        --  Each lane's door waits in that lane's room.  The door's
        --  thread reads its door alone, so a delivery fails only there.
        when V2_Delivery_Transient =>
          From_State = V2_Egress_Of (Lane),
        --  A lane at its limit: whoever would have put the control at
        --  the door puts it in the door's room instead.
        when V2_Lane_Full =>
          From_State in V2_Tmp | V2_Ingress | V2_Ready | V2_Scheduling,
        when V2_Local_Storage_Unavailable =>
          From_State in V2_Local | V2_Stalled,
        --  A worker takes a control that was ready, or one whose wait
        --  is over, so a failure can strike either.
        when V2_Work_Transient
           | V2_Remote_Work_Transient =>
          From_State in V2_Ready | V2_Scheduling,
        when V2_Work_Permanent
           | V2_Work_Exhausted
           | V2_Work_Invalid =>
          From_State in V2_Ready | V2_Scheduling
                        | V2_Egress_State | V2_Local | V2_Audience_State
                        | V2_Deferred_State | V2_Stalled,
        --  Recovery reaches anything not already finished and not
        --  still being written.
        when V2_Startup_Invalid =>
          From_State in V2_Ingress | V2_Validation | V2_Ready
                        | V2_Scheduling | V2_Egress_State | V2_Local
                        | V2_Audience_State | V2_Deferred_State | V2_Stalled);

   --  One line, because the table now lives in the two functions
   --  above and nowhere else.  It was written out in full here while
   --  they were being extracted, so that the proof had to show the two
   --  forms agreed; they did, and keeping the long version would have
   --  made a third copy to keep in step.
   function V2_Transition_Allowed
     (From_State : V2_Spool_State;
      To_State   : V2_Spool_State;
      Reason     : V2_Transition_Reason) return Boolean
   is
     (V2_Can_Leave (From_State, Reason, V2_Lane_Of (To_State))
      and then To_State = V2_Next_State (Reason, V2_Lane_Of (To_State)));

   --  Nothing to run: the proof is the point, and it is done against
   --  the table by the postcondition alone.
   procedure Lemma_Only_Tmp_Is_Initial is null;
   procedure Lemma_Terminal_Is_Final is null;
   procedure Lemma_Every_State_Reaches_The_End is null;
   procedure Lemma_Retrying_Is_Finite is null;
   procedure Lemma_Claimable_Is_Schedulable is null;
   procedure Lemma_Final_Is_One_Move_Away is null;
   procedure Lemma_Invalid_Stops_And_Does_Not_Destroy is null;
   procedure Lemma_A_Control_Keeps_Its_Lane is null;
   procedure Lemma_Audience_Is_One_Try is null;
   procedure Lemma_Lane_Full_Waits_In_Its_Lane is null;
   procedure Lemma_Overflow_Once is null;

   function V2_Can_Acknowledge (State : V2_Spool_State) return Boolean is
   begin
      return State in V2_Final_State;
   end V2_Can_Acknowledge;

   function V2_Needs_Startup_Recovery
     (State : V2_Spool_State) return Boolean
   is
   begin
      pragma Unreferenced (State);
      --  Nothing is left mid-flight on disk: a stage works a control in
      --  place and moves it only when the step is done.
      return False;
   end V2_Needs_Startup_Recovery;

   function Valid_V2_Shard_Name (Value : String) return Boolean is
   begin
      return Value'Length = 1
        and then Value (Value'First) in '0' .. '9' | 'A' .. 'F';
   end Valid_V2_Shard_Name;

   function Valid_V2_Control_File_Name (Value : String) return Boolean is
     (Value'Length = V2_Queue_File_Length
      and then
        Value
          (Value'Last - 4 .. Value'Last) = ".json"
      and then Valid_V2_Queue_ID
        (Value (Value'First .. Value'Last - 5)));

   function V2_Queue_ID_From_File_Name (Value : String) return String is
   begin
      declare
         Normalized : constant String (1 .. V2_Queue_File_Length) := Value;
      begin
         pragma Assert (Valid_V2_Queue_ID (Normalized (1 .. 20)));
         return Normalized (1 .. 20);
      end;
   end V2_Queue_ID_From_File_Name;

   function Decimal_Value
     (Value : String;
      First : Positive;
      Last  : Positive) return Natural
     with
       Pre =>
         Value'First = 1
         and then First <= Last
         and then Last - First <= 3
         and then Last <= Value'Last
         and then (for all Index in First .. Last => Value (Index) in '0' .. '9');

   function Decimal_Value
     (Value : String;
      First : Positive;
      Last  : Positive) return Natural
   is
      Result : Natural := 0;
   begin
      for Index in First .. Last loop
         pragma Loop_Invariant (Index - First <= 3);
         pragma Loop_Invariant
           (Result <=
              (case Index - First is
                 when 0 => 0,
                 when 1 => 9,
                 when 2 => 99,
                 when others => 999));
         Result := Result * 10
           + (Character'Pos (Value (Index)) - Character'Pos ('0'));
      end loop;
      return Result;
   end Decimal_Value;

   function Valid_V2_Minute_Bucket (Value : String) return Boolean is
   begin
      if Value'Length /= 14 then
         return False;
      end if;
      declare
         Normalized : constant String (1 .. 14) := Value;
      begin
         if Normalized (9) /= 'T'
           or else Normalized (14) /= 'Z'
           or else
             (for some Index in 1 .. 8 =>
                Normalized (Index) not in '0' .. '9')
           or else
             (for some Index in 10 .. 13 =>
                Normalized (Index) not in '0' .. '9')
         then
            return False;
         end if;
         return Decimal_Value (Normalized, 1, 4) in 1970 .. 9999
           and then Decimal_Value (Normalized, 5, 6) in 1 .. 12
           and then Decimal_Value (Normalized, 7, 8) in 1 .. 31
           and then Decimal_Value (Normalized, 10, 11) <= 23
           and then Decimal_Value (Normalized, 12, 13) <= 59;
      end;
   end Valid_V2_Minute_Bucket;

   function Valid_V2_Month_Bucket (Value : String) return Boolean is
   begin
      if Value'Length /= 6 then
         return False;
      end if;
      declare
         Normalized : constant String (1 .. 6) := Value;
      begin
         return (for all Ch of Normalized => Ch in '0' .. '9')
           and then Decimal_Value (Normalized, 1, 4) in 1970 .. 9999
           and then Decimal_Value (Normalized, 5, 6) in 1 .. 12;
      end;
   end Valid_V2_Month_Bucket;

   function Valid_V2_UID_Bytes (UID : String) return Boolean is
   begin
      if UID'Length not in 1 .. V2_User_UID_Max_Bytes then
         return False;
      end if;

      declare
         Normalized : constant String (1 .. UID'Length) := UID;
         Index      : Natural := 1;
      begin
         while Index <= Normalized'Last loop
            declare
               First : constant Natural := Character'Pos (Normalized (Index));
            begin
               if First = 0 then
                  return False;
               elsif First <= 16#7F# then
                  Index := Index + 1;
               elsif First in 16#C2# .. 16#DF# then
                  if Normalized'Last - Index < 1
                    or else
                      Character'Pos (Normalized (Index + 1))
                        not in 16#80# .. 16#BF#
                  then
                     return False;
                  end if;
                  Index := Index + 2;
               elsif First in 16#E0# .. 16#EF# then
                  if Normalized'Last - Index < 2 then
                     return False;
                  end if;
                  declare
                     Second : constant Natural :=
                       Character'Pos (Normalized (Index + 1));
                     Third  : constant Natural :=
                       Character'Pos (Normalized (Index + 2));
                  begin
                     if Third not in 16#80# .. 16#BF#
                       or else
                         (First = 16#E0#
                          and then Second not in 16#A0# .. 16#BF#)
                       or else
                         (First = 16#ED#
                          and then Second not in 16#80# .. 16#9F#)
                       or else
                         (First not in 16#E0# | 16#ED#
                          and then Second not in 16#80# .. 16#BF#)
                     then
                        return False;
                     end if;
                  end;
                  Index := Index + 3;
               elsif First in 16#F0# .. 16#F4# then
                  if Normalized'Last - Index < 3 then
                     return False;
                  end if;
                  declare
                     Second : constant Natural :=
                       Character'Pos (Normalized (Index + 1));
                     Third  : constant Natural :=
                       Character'Pos (Normalized (Index + 2));
                     Fourth : constant Natural :=
                       Character'Pos (Normalized (Index + 3));
                  begin
                     if Third not in 16#80# .. 16#BF#
                       or else Fourth not in 16#80# .. 16#BF#
                       or else
                         (First = 16#F0#
                          and then Second not in 16#90# .. 16#BF#)
                       or else
                         (First = 16#F4#
                          and then Second not in 16#80# .. 16#8F#)
                       or else
                         (First in 16#F1# .. 16#F3#
                          and then Second not in 16#80# .. 16#BF#)
                     then
                        return False;
                     end if;
                  end;
                  Index := Index + 4;
               else
                  return False;
               end if;
            end;
            pragma Loop_Invariant (Index in 1 .. Normalized'Last + 1);
         end loop;
      end;
      return True;
   end Valid_V2_UID_Bytes;

   function V2_Base32hex_Character (Value : Natural) return Character
     with
       Global => null,
       Pre => Value <= 31,
       Post => V2_Base32hex_Character'Result in '0' .. '9' | 'a' .. 'v';

   function V2_Base32hex_Character (Value : Natural) return Character is
   begin
      if Value <= 9 then
         return Character'Val (Character'Pos ('0') + Value);
      end if;
      return Character'Val (Character'Pos ('a') + Value - 10);
   end V2_Base32hex_Character;

   function V2_Base32hex_Value (Ch : Character) return Natural
     with
       Global => null,
       Post => V2_Base32hex_Value'Result <= 31;

   function V2_Base32hex_Value (Ch : Character) return Natural is
   begin
      if Ch in '0' .. '9' then
         return Character'Pos (Ch) - Character'Pos ('0');
      elsif Ch in 'a' .. 'v' then
         return Character'Pos (Ch) - Character'Pos ('a') + 10;
      end if;
      return 0;
   end V2_Base32hex_Value;

   function V2_Power_Of_Two (Exponent : Natural) return Positive
     with
       Global => null,
       Pre => Exponent <= 7,
       Post => V2_Power_Of_Two'Result <= 128;

   function V2_Power_Of_Two (Exponent : Natural) return Positive is
   begin
      case Exponent is
         when 0 => return 1;
         when 1 => return 2;
         when 2 => return 4;
         when 3 => return 8;
         when 4 => return 16;
         when 5 => return 32;
         when 6 => return 64;
         when 7 => return 128;
         when others => return 1;
      end case;
   end V2_Power_Of_Two;

   function V2_Padded_Raw_Bit
     (Value        : String;
      Bit_Position : Natural) return Natural
     with
       Global => null,
       Pre =>
         Value'Length in 1 .. V2_User_UID_Max_Bytes
         and then Bit_Position <= Value'Length * 8 + 4,
       Post => V2_Padded_Raw_Bit'Result <= 1;

   function V2_Padded_Raw_Bit
     (Value        : String;
      Bit_Position : Natural) return Natural
   is
      Total_Bits : constant Natural := Value'Length * 8;
      Normalized : constant String (1 .. Value'Length) := Value;
   begin
      if Bit_Position >= Total_Bits then
         return 0;
      end if;
      declare
         Byte_Offset : constant Natural := Bit_Position / 8;
         Bit_Offset  : constant Natural := 7 - Bit_Position mod 8;
         Byte_Value  : constant Natural :=
           Character'Pos (Normalized (1 + Byte_Offset));
      begin
         return (Byte_Value / V2_Power_Of_Two (Bit_Offset)) mod 2;
      end;
   end V2_Padded_Raw_Bit;

   function V2_Encoded_Bit
     (Value        : String;
      Bit_Position : Natural) return Natural
     with
       Global => null,
       Pre =>
         Value'Length in 2 .. 205
         and then Bit_Position < (Value'Length * 5 / 8) * 8,
       Post => V2_Encoded_Bit'Result <= 1;

   function V2_Encoded_Bit
     (Value        : String;
      Bit_Position : Natural) return Natural
   is
      Normalized  : constant String (1 .. Value'Length) := Value;
      Group_Offset : constant Natural := Bit_Position / 5;
      Bit_Offset   : constant Natural := 4 - Bit_Position mod 5;
      Group_Value  : constant Natural :=
        V2_Base32hex_Value (Normalized (1 + Group_Offset));
   begin
      return (Group_Value / V2_Power_Of_Two (Bit_Offset)) mod 2;
   end V2_Encoded_Bit;

   function V2_Base32hex_Encode (Value : String) return String
     with
       Global => null,
       Pre => Value'Length in 1 .. V2_User_UID_Max_Bytes,
       Post =>
         V2_Base32hex_Encode'Result'Length =
           (Value'Length * 8 + 4) / 5;

   function V2_Base32hex_Encode (Value : String) return String is
      Encoded_Length : constant Positive := (Value'Length * 8 + 4) / 5;
      Result         : String (1 .. Encoded_Length) := [others => '0'];
   begin
      for Group in Result'Range loop
         declare
            First_Bit : constant Natural := (Group - Result'First) * 5;
            Value_5   : constant Natural :=
              V2_Padded_Raw_Bit (Value, First_Bit) * 16
              + V2_Padded_Raw_Bit (Value, First_Bit + 1) * 8
              + V2_Padded_Raw_Bit (Value, First_Bit + 2) * 4
              + V2_Padded_Raw_Bit (Value, First_Bit + 3) * 2
              + V2_Padded_Raw_Bit (Value, First_Bit + 4);
         begin
            pragma Assert (Value_5 <= 31);
            Result (Group) := V2_Base32hex_Character (Value_5);
         end;
         pragma Loop_Invariant
           (for all Written in Result'First .. Group =>
              Result (Written) in '0' .. '9' | 'a' .. 'v');
      end loop;
      return Result;
   end V2_Base32hex_Encode;

   function V2_Base32hex_Decode (Value : String) return String
     with
       Global => null,
       Pre =>
         Value'Length in 2 .. 205,
       Post =>
         V2_Base32hex_Decode'Result'Length = Value'Length * 5 / 8;

   function V2_Base32hex_Decode (Value : String) return String is
      Decoded_Length : constant Positive := Value'Length * 5 / 8;
      Result         : String (1 .. Decoded_Length);
   begin
      for Byte_Index in Result'Range loop
         declare
            First_Bit : constant Natural := (Byte_Index - Result'First) * 8;
            Value_8   : constant Natural :=
              V2_Encoded_Bit (Value, First_Bit) * 128
              + V2_Encoded_Bit (Value, First_Bit + 1) * 64
              + V2_Encoded_Bit (Value, First_Bit + 2) * 32
              + V2_Encoded_Bit (Value, First_Bit + 3) * 16
              + V2_Encoded_Bit (Value, First_Bit + 4) * 8
              + V2_Encoded_Bit (Value, First_Bit + 5) * 4
              + V2_Encoded_Bit (Value, First_Bit + 6) * 2
              + V2_Encoded_Bit (Value, First_Bit + 7);
         begin
            pragma Assert (Value_8 <= 255);
            Result (Byte_Index) := Character'Val (Value_8);
         end;
      end loop;
      return Result;
   end V2_Base32hex_Decode;

   function V2_User_Partition (UID : String) return String is
      Encoded : constant String := V2_Base32hex_Encode (UID);
      Result  : String (1 .. Encoded'Length + 4) := (others => '0');
   begin
      Result (1 .. 4) := "p-u-";
      Result (5 .. Result'Last) := Encoded;
      return Result;
   end V2_User_Partition;

   function Valid_V2_User_Partition (Value : String) return Boolean is
   begin
      if Value'Length not in 6 .. V2_User_Partition_Max then
         return False;
      end if;

      declare
         Normalized : constant String (1 .. Value'Length) := Value;
         Encoded    : constant String :=
           Normalized (5 .. Normalized'Last);
      begin
         if Normalized (1 .. 4) /= "p-u-"
           or else Encoded'Length not in 2 .. 205
           or else
             (for some Ch of Encoded => Ch not in '0' .. '9' | 'a' .. 'v')
         then
            return False;
         end if;
         declare
            Decoded : constant String := V2_Base32hex_Decode (Encoded);
         begin
            return Valid_V2_UID_Bytes (Decoded)
              and then V2_Base32hex_Encode (Decoded) = Encoded;
         end;
      end;
   end Valid_V2_User_Partition;

   function V2_UID_From_Partition (Value : String) return String is
   begin
      declare
         Normalized : constant String (1 .. Value'Length) := Value;
      begin
         return V2_Base32hex_Decode
           (Normalized (5 .. Normalized'Last));
      end;
   end V2_UID_From_Partition;

   function V2_Local_Partition
     (UID      : String;
      Timeline : V2_Local_Timeline) return String
   is
   begin
      case Timeline is
         when V2_Local_Federated =>
            return "p-l-g-f";
         when V2_Local_Home =>
            return "p-l-u-" & V2_Base32hex_Encode (UID) & "-h";
         when V2_Local_Notifications =>
            return "p-l-u-" & V2_Base32hex_Encode (UID) & "-n";
         when V2_Local_Groups =>
            return "p-l-u-" & V2_Base32hex_Encode (UID) & "-g";
         when V2_Local_Authored =>
            return "p-l-u-" & V2_Base32hex_Encode (UID) & "-a";
      end case;
   end V2_Local_Partition;

   function Parse_V2_Partition (Value : String) return V2_Partition_Kind is
   begin
      if Value = "p-g" then
         return V2_Global_Work_Partition;
      elsif Valid_V2_User_Partition (Value) then
         return V2_User_Work_Partition;
      elsif Value = "p-l-g-f" then
         return V2_Local_Federated_Partition;
      elsif Value'Length in 10 .. V2_Local_Partition_Max then
         declare
            Normalized : constant String (1 .. Value'Length) := Value;
            Encoded    : constant String :=
              Normalized (7 .. Normalized'Last - 2);
            Suffix     : constant String :=
              Normalized (Normalized'Last - 1 .. Normalized'Last);
         begin
            if Normalized (1 .. 6) /= "p-l-u-"
              or else Suffix not in "-h" | "-n" | "-g" | "-a"
              or else Encoded'Length not in 2 .. 205
              or else
                (for some Ch of Encoded =>
                   Ch not in '0' .. '9' | 'a' .. 'v')
            then
               return V2_Invalid_Partition;
            end if;
            declare
               Decoded : constant String := V2_Base32hex_Decode (Encoded);
            begin
               if not Valid_V2_UID_Bytes (Decoded)
                 or else V2_Base32hex_Encode (Decoded) /= Encoded
               then
                  return V2_Invalid_Partition;
               elsif Suffix = "-h" then
                  return V2_Local_Home_Partition;
               elsif Suffix = "-n" then
                  return V2_Local_Notifications_Partition;
               elsif Suffix = "-g" then
                  return V2_Local_Groups_Partition;
               else
                  return V2_Local_Authored_Partition;
               end if;
            end;
         end;
      end if;
      return V2_Invalid_Partition;
   end Parse_V2_Partition;

   function Valid_V2_Partition (Value : String) return Boolean is
     (Parse_V2_Partition (Value) /= V2_Invalid_Partition);

   function V2_Partition_UID (Value : String) return String is
      Kind : constant V2_Partition_Kind := Parse_V2_Partition (Value);
   begin
      case Kind is
         when V2_User_Work_Partition =>
            if Value'Length not in 6 .. V2_User_Partition_Max then
               return "";
            end if;
            declare
               Normalized : constant String (1 .. Value'Length) := Value;
               Encoded    : constant String :=
                 Normalized (5 .. Normalized'Last);
            begin
               if Encoded'Length not in 2 .. 205 then
                  return "";
               end if;
               return V2_Base32hex_Decode (Encoded);
            end;
         when V2_Local_Home_Partition
            | V2_Local_Notifications_Partition
            | V2_Local_Groups_Partition
            | V2_Local_Authored_Partition =>
            if Value'Length not in 10 .. V2_Local_Partition_Max then
               return "";
            end if;
            declare
               Normalized : constant String (1 .. Value'Length) := Value;
               Encoded    : constant String :=
                 Normalized (7 .. Normalized'Last - 2);
            begin
               if Encoded'Length not in 2 .. 205 then
                  return "";
               end if;
               return V2_Base32hex_Decode (Encoded);
            end;
         when others =>
            return "";
      end case;
   end V2_Partition_UID;

   function Valid_V2_Logical_ID (Value : String) return Boolean is
   begin
      return Value'Length = 0
        or else
          (Value'Length = 64
           and then
             (for all Ch of Value =>
                Ch in '0' .. '9' or else Ch in 'a' .. 'f'));
   end Valid_V2_Logical_ID;

   function V2_Logical_Domain_Name
     (Domain : V2_Logical_Domain) return String
   is
   begin
      case Domain is
         when V2_Input             => return "input";
         when V2_Input_Raw         => return "input-raw";
         when V2_Input_Child       => return "input-child";
         when V2_Message_Child     => return "message-child";
         when V2_Scheduled_Logical => return "scheduled";
         when V2_Instance_Probe    => return "instance-probe";
         when V2_Legacy_Import     => return "legacy-import";
      end case;
   end V2_Logical_Domain_Name;

   function V2_Logical_Domain_Arity
     (Domain : V2_Logical_Domain) return Positive
   is
   begin
      case Domain is
         when V2_Input | V2_Input_Raw | V2_Input_Child
            | V2_Message_Child | V2_Scheduled_Logical =>
            return 2;
         when V2_Instance_Probe =>
            return 1;
         when V2_Legacy_Import =>
            return 2;
      end case;
   end V2_Logical_Domain_Arity;

   function V2_Logical_Inputs_Valid
     (Domain : V2_Logical_Domain;
      Count  : Natural) return Boolean
   is
   begin
      return Count = V2_Logical_Domain_Arity (Domain);
   end V2_Logical_Inputs_Valid;

   function Decide_V2_Logical_Identity
     (Logical_ID : String;
      Presence   : V2_Logical_Presence) return V2_Logical_Decision
   is
   begin
      if not Valid_V2_Logical_ID (Logical_ID) then
         return V2_Invalid_Logical_Identity;
      elsif Logical_ID'Length = 0 then
         return V2_No_Logical_Identity;
      end if;

      case Presence is
         when V2_Logical_Absent =>
            return V2_Logical_Available;
         when V2_Logical_Live =>
            return V2_Already_Present;
         when V2_Logical_Acquired_Quarantine =>
            return V2_Previously_Quarantined;
         when V2_Logical_In_Flight =>
            return V2_Publication_In_Flight;
      end case;
   end Decide_V2_Logical_Identity;
end Dasyure_Spool_Helpers;
