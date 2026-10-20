with Ada.Finalization;
with Interfaces;
with System;
with Native_JSON;

package Native_JSON_Values is
   use type Native_JSON.Result;
   type Value_Kind is (Null_Value, Boolean_Value, Integer_Value, Real_Value,
                      String_Value, Array_Value, Object_Value);
   type Value is new Ada.Finalization.Controlled with private;
   Invalid_JSON : exception;
   Resource_Limit : exception;
   Wrong_Type : exception;
   function Read (Input : String;
                  Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value;
   function Kind (Item : Value) return Value_Kind;
   function Has_Field (Item : Value; Name : String) return Boolean;
   function Field (Item : Value; Name : String) return Value;
   function Length (Item : Value) return Natural;
   function Element (Item : Value; Index : Positive) return Value;
   function As_String (Item : Value) return String;
   function As_Integer (Item : Value) return Interfaces.Integer_64;
   function As_Real (Item : Value) return Long_Float;
   function As_Boolean (Item : Value) return Boolean;
   function Create (Data : String;
                    Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value;
   function Create (Data : Interfaces.Integer_64) return Value;
   function Create (Data : Long_Float) return Value;
   function Create (Data : Boolean) return Value;
   function Create_Object return Value;
   function Create_Array return Value;
   function Create_Null return Value;
   -- Pins an immutable snapshot throughout the callback, even if the caller
   -- replaces its own variable during iteration. Callback exceptions propagate.
   procedure Iterate
     (Item : Value; Process : not null access procedure (Name : String; Data : Value));
   procedure Serialize
     (Item : Value; Output : out String; Last : out Natural;
      Status : out Native_JSON.Result;
      Budget : Native_JSON.Allocation_Budget := 8_388_608)
     with Post => Last <= Output'Length
       and then (if Status /= Native_JSON.OK then Last = 0);
   -- In-place field/element update when Item is the only handle on its
   -- document (no alias can observe it).  Done is False when the document
   -- is shared: the caller then uses the functional With_Field.
   procedure Mutate
     (Item : in out Value; Data : Value; Name : String; Operation : Natural;
      Done : out Boolean);
   function With_Field
     (Item : Value; Name : String; Data : Value;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value;
   function Without_Field
     (Item : Value; Name : String;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value;
   function With_Element
     (Item : Value; Data : Value;
      Budget : Native_JSON.Allocation_Budget := 8_388_608) return Value;
   -- Values are immutable. Assignment and child extraction retain the arena;
   -- a child remains valid after the parent is finalized. No borrowed C pointer
   -- is exposed. This API does not yet replace GNATCOLL's mutable alias model.
private
   type Value is new Ada.Finalization.Controlled with record
      Owner : System.Address := System.Null_Address;
      Node : System.Address := System.Null_Address;
   end record;
   overriding procedure Adjust (Item : in out Value);
   overriding procedure Finalize (Item : in out Value);
end Native_JSON_Values;
