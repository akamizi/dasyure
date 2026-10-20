with Interfaces.C;
with JSON_Limits;
package body Native_JSON_Values is
   package C renames Interfaces.C;
   use type C.int;
   use type C.size_t;
   use type System.Address;
   function Open (Input : System.Address; Size, Budget : C.size_t;
                  Owner, Node : out System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_json_open";
   procedure Retain (Owner : System.Address)
     with Import, Convention => C, External_Name => "xeno_json_retain";
   procedure Release (Owner : System.Address)
     with Import, Convention => C, External_Name => "xeno_json_release";
   function Node_Kind (Node : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_json_kind";
   function Node_Field (Node, Name : System.Address; Size : C.size_t) return System.Address
     with Import, Convention => C, External_Name => "xeno_json_field";
   function Node_Length (Node : System.Address) return C.size_t
     with Import, Convention => C, External_Name => "xeno_json_length";
   function Node_Element (Node : System.Address; Index : C.size_t) return System.Address
     with Import, Convention => C, External_Name => "xeno_json_element";
   function Copy_String (Node, Output : System.Address; Capacity : C.size_t) return C.int
     with Import, Convention => C, External_Name => "xeno_json_string";
   function Integer_Data (Node : System.Address) return C.long_long
     with Import, Convention => C, External_Name => "xeno_json_integer";
   function Real_Data (Node : System.Address) return C.double
     with Import, Convention => C, External_Name => "xeno_json_real";
   function Boolean_Data (Node : System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_json_boolean";
   function Dump
     (Node, Output : System.Address; Capacity, Budget : C.size_t;
      Last : out C.size_t) return C.int
     with Import, Convention => C, External_Name => "xeno_json_dump";
   function Transform
     (Node, Data, Name : System.Address; Length : C.size_t;
      Operation : C.int; Budget : C.size_t;
      Owner, Result_Node : out System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_json_transform";
   function Mutate_Node
     (Owner, Node, Data, Name : System.Address; Length : C.size_t;
      Operation : C.int) return C.int
     with Import, Convention => C, External_Name => "xeno_json_mutate";
   function Construct
     (Kind : C.int; Text : System.Address; Length : C.size_t;
      Integer_Data : C.long_long; Real_Data : C.double; Budget : C.size_t;
      Owner, Node : out System.Address) return C.int
     with Import, Convention => C, External_Name => "xeno_json_create";
   function First (Node : System.Address) return System.Address
     with Import, Convention => C, External_Name => "xeno_json_first";
   function Next (Node, Cursor : System.Address) return System.Address
     with Import, Convention => C, External_Name => "xeno_json_next";
   function Key_Size (Cursor : System.Address) return C.size_t
     with Import, Convention => C, External_Name => "xeno_json_key_size";
   function Copy_Key (Cursor, Output : System.Address; Capacity : C.size_t) return C.int
     with Import, Convention => C, External_Name => "xeno_json_key";
   function Iter_Value (Cursor : System.Address) return System.Address
     with Import, Convention => C, External_Name => "xeno_json_iter_value";

   function New_Value
     (Kind : Value_Kind; Text : String := "";
      Integer_Data : C.long_long := 0; Real_Data : C.double := 0.0;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value
   is
      Code : C.int;
   begin
      if Text'Length > JSON_Limits.Max_Input then raise Resource_Limit; end if;
      return Result : Value do
         Code := Construct
           (Value_Kind'Pos (Kind), Text'Address, C.size_t (Text'Length),
            Integer_Data, Real_Data, C.size_t (Budget), Result.Owner, Result.Node);
         if Code in 2 | 3 then raise Resource_Limit;
         elsif Code /= 0 then raise Invalid_JSON; end if;
      end return;
   end New_Value;

   function Create (Data : String;
                    Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value is
     (New_Value (String_Value, Text => Data, Budget => Budget));
   function Create (Data : Interfaces.Integer_64) return Value is
     (New_Value (Integer_Value, Integer_Data => C.long_long (Data), Budget => 1_024));
   function Create (Data : Long_Float) return Value is
     (New_Value (Real_Value, Real_Data => C.double (Data), Budget => 1_024));
   function Create (Data : Boolean) return Value is
     (New_Value (Boolean_Value, Integer_Data => Boolean'Pos (Data), Budget => 1_024));
   function Create_Object return Value is (New_Value (Object_Value, Budget => 1_024));
   function Create_Array return Value is (New_Value (Array_Value, Budget => 1_024));
   function Create_Null return Value is (New_Value (Null_Value, Budget => 1_024));

   procedure Iterate
     (Item : Value; Process : not null access procedure (Name : String; Data : Value))
   is
      Snapshot : constant Value := Item;
      Cursor : System.Address;
      Size : C.size_t;
   begin
      if Kind (Snapshot) /= Object_Value then raise Wrong_Type; end if;
      Cursor := First (Snapshot.Node);
      while Cursor /= System.Null_Address loop
         Size := Key_Size (Cursor);
         if Size > JSON_Limits.Max_Input then raise Resource_Limit; end if;
         declare
            Name : String (1 .. Natural (Size));
            Child : Value;
         begin
            if Copy_Key (Cursor, Name'Address, Size) = 0 then raise Invalid_JSON; end if;
            Child.Owner := Snapshot.Owner;
            Child.Node := Iter_Value (Cursor);
            Retain (Child.Owner);
            Process (Name, Child);
         end;
         Cursor := Next (Snapshot.Node, Cursor);
      end loop;
   end Iterate;

   overriding procedure Adjust (Item : in out Value) is
   begin
      Retain (Item.Owner);
   end Adjust;
   overriding procedure Finalize (Item : in out Value) is
   begin
      Release (Item.Owner);
      Item.Owner := System.Null_Address;
      Item.Node := System.Null_Address;
   end Finalize;
   function Read (Input : String;
                  Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value is
      Code : C.int;
   begin
      case JSON_Limits.Check (Input) is
         when JSON_Limits.Input_Too_Large | JSON_Limits.Nesting_Too_Deep =>
            raise Resource_Limit;
         when JSON_Limits.Accepted => null;
      end case;
      return Result : Value do
         Code := Open (Input'Address, C.size_t (Input'Length), C.size_t (Budget),
                       Result.Owner, Result.Node);
         if Code = 2 then raise Resource_Limit;
         elsif Code /= 0 then raise Invalid_JSON; end if;
      end return;
   end Read;
   function Kind (Item : Value) return Value_Kind is
     (Value_Kind'Val (Node_Kind (Item.Node)));
   function Has_Field (Item : Value; Name : String) return Boolean is
     (Kind (Item) = Object_Value and then
        Node_Field (Item.Node, Name'Address, C.size_t (Name'Length)) /= System.Null_Address);
   function Field (Item : Value; Name : String) return Value is
   begin
      if Kind (Item) /= Object_Value then raise Wrong_Type; end if;
      return Result : Value do
         Result.Node := Node_Field (Item.Node, Name'Address, C.size_t (Name'Length));
         if Result.Node /= System.Null_Address then
            Result.Owner := Item.Owner;
            Retain (Result.Owner);
         end if;
      end return;
   end Field;
   function Length (Item : Value) return Natural is
      Size : C.size_t;
   begin
      if Kind (Item) not in Array_Value | Object_Value | String_Value then
         raise Wrong_Type;
      end if;
      Size := Node_Length (Item.Node);
      if Size > C.size_t (Natural'Last) then raise Resource_Limit; end if;
      return Natural (Size);
   end Length;
   function Element (Item : Value; Index : Positive) return Value is
   begin
      if Kind (Item) /= Array_Value then raise Wrong_Type; end if;
      if Index > Length (Item) then raise Constraint_Error; end if;
      return Result : Value do
         Result.Node := Node_Element (Item.Node, C.size_t (Index - 1));
         Result.Owner := Item.Owner;
         Retain (Result.Owner);
      end return;
   end Element;
   function As_String (Item : Value) return String is
   begin
      if Kind (Item) /= String_Value then raise Wrong_Type; end if;
      return Result : String (1 .. Length (Item)) do
         if Copy_String (Item.Node, Result'Address, C.size_t (Result'Length)) = 0 then
            raise Wrong_Type;
         end if;
      end return;
   end As_String;
   function As_Integer (Item : Value) return Interfaces.Integer_64 is
   begin
      if Kind (Item) /= Integer_Value then raise Wrong_Type; end if;
      return Interfaces.Integer_64 (Integer_Data (Item.Node));
   end As_Integer;
   function As_Real (Item : Value) return Long_Float is
   begin
      if Kind (Item) /= Real_Value then raise Wrong_Type; end if;
      return Long_Float (Real_Data (Item.Node));
   end As_Real;
   function As_Boolean (Item : Value) return Boolean is
   begin
      if Kind (Item) /= Boolean_Value then raise Wrong_Type; end if;
      return Boolean_Data (Item.Node) /= 0;
   end As_Boolean;

   procedure Serialize
     (Item : Value; Output : out String; Last : out Natural;
      Status : out Native_JSON.Result;
      Budget : Native_JSON.Allocation_Budget := 8_388_608)
   is
      Count : C.size_t := 0;
      Code : C.int;
   begin
      --  The buffer is not pre-filled: callers read Output (1 .. Last) only, and
      --  zeroing megabytes per call was half of the process's CPU time.
      
      Last := 0;
      Code := Dump (Item.Node, Output'Address, C.size_t (Output'Length),
                    C.size_t (Budget), Count);
      case Code is
         when 0 =>
            if Count <= C.size_t (Output'Length) then
               Last := Natural (Count);
               Status := Native_JSON.OK;
               return;
            end if;
            Status := Native_JSON.Internal_Error;
         when 2 => Status := Native_JSON.Memory_Limit;
         when 3 => Status := Native_JSON.Output_Limit;
         when others => Status := Native_JSON.Internal_Error;
      end case;
      Output (Output'First .. Output'First - 1
              + Natural'Min (Natural (Count), Output'Length)) :=
        [others => Character'Val (0)];
   exception
      when others =>
         Last := 0;
         Output (Output'First .. Output'First - 1
                 + Natural'Min (Natural (Count), Output'Length)) :=
           [others => Character'Val (0)];
         Status := Native_JSON.Internal_Error;
   end Serialize;

   function Changed
     (Item : Value; Data : Value; Name : String; Operation : C.int;
      Budget : Native_JSON.Allocation_Budget) return Value
   is
      Code : C.int;
   begin
      if Name'Length > JSON_Limits.Max_Input then raise Resource_Limit; end if;
      return Result : Value do
         Code := Transform
           (Item.Node, Data.Node, Name'Address, C.size_t (Name'Length),
            Operation, C.size_t (Budget), Result.Owner, Result.Node);
         case Code is
            when 0 => null;
            when 2 | 3 | 7 => raise Resource_Limit;
            when 4 => raise Wrong_Type;
            when others => raise Invalid_JSON;
         end case;
      end return;
   end Changed;

   procedure Mutate
     (Item : in out Value; Data : Value; Name : String; Operation : Natural;
      Done : out Boolean)
   is
      Code : C.int;
   begin
      Done := False;
      if Item.Owner = System.Null_Address or else Name'Length > JSON_Limits.Max_Input then
         return;
      end if;
      Code := Mutate_Node
        (Item.Owner, Item.Node, Data.Node, Name'Address, C.size_t (Name'Length),
         C.int (Operation));
      case Code is
         when 0 => Done := True;
         --  Shared document, or this document's budget/depth exhausted: the
         --  functional path decides with the caller's own budget.
         when 2 | 6 | 7 => Done := False;
         when 4 => raise Wrong_Type;
         when others => raise Invalid_JSON;
      end case;
   end Mutate;

   function With_Field
     (Item : Value; Name : String; Data : Value;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value is
     (Changed (Item, Data, Name, 0, Budget));

   function Without_Field
     (Item : Value; Name : String;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value
   is
      Empty : Value;
   begin
      return Changed (Item, Empty, Name, 1, Budget);
   end Without_Field;

   function With_Element
     (Item : Value; Data : Value;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value is
     (Changed (Item, Data, "", 2, Budget));
end Native_JSON_Values;
