
package Stabbypossum_JSON_Lexical_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Lexical_Mode is
     (Expect_JSON_Value,
      Expect_Object_Name_Or_End,
      Expect_Object_Colon,
      Expect_Object_Comma_Or_End,
      Expect_Array_Value_Or_End,
      Expect_Array_Comma_Or_End,
      Reading_String,
      Reading_String_Escape,
      Reading_Unicode_Escape,
      Reading_Number,
      Reading_Literal,
      JSON_Complete,
      JSON_Invalid);

   type Container_Kind is (Object_Container, Array_Container);
   type String_Context is
     (Member_Name_String,
      Ordinary_Value_String,
      Acquired_Body_Base64_String);
   type Duplicate_Key_Decision is (Unique_Key, Duplicate_Key);

   type Counter_Result is record
      Allowed : Boolean;
      Value   : Natural;
   end record;

   function Add_One_Bounded
     (Current : Natural;
      Limit   : Positive) return Counter_Result
     with
       Global => null,
       Post =>
         (if Add_One_Bounded'Result.Allowed then
            Add_One_Bounded'Result.Value = Current + 1
            and then Add_One_Bounded'Result.Value <= Limit
          else Add_One_Bounded'Result.Value = Current);

   function Enter_JSON_Value (Current_Nodes : Natural) return Counter_Result
     with Global => null;

   function Enter_Container (Current_Depth : Natural) return Counter_Result
     with Global => null;

   function Add_Container_Entry
     (Kind          : Container_Kind;
      Current_Count : Natural) return Counter_Result
     with Global => null;

   function String_Length_Allowed
     (Context : String_Context;
      Bytes   : Natural) return Boolean
     with Global => null;

   function Decide_Duplicate_Key
     (Decoded_Names_Equal : Boolean) return Duplicate_Key_Decision
     with
       Global => null,
       Post =>
         Decide_Duplicate_Key'Result =
           (if Decoded_Names_Equal then Duplicate_Key else Unique_Key);

   function Valid_Root_Completion
     (Mode           : Lexical_Mode;
      Depth          : Natural;
      Node_Count     : Natural;
      Trailing_Bytes : Natural) return Boolean
     with Global => null;
end Stabbypossum_JSON_Lexical_Helpers;
