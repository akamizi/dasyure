with Stabbypossum_Sanitization_Helpers;
package body Stabbypossum_JSON_Lexical_Helpers
  with SPARK_Mode
is
   function Add_One_Bounded
     (Current : Natural;
      Limit   : Positive) return Counter_Result
   is
   begin
      if Current >= Limit then
         return (Allowed => False, Value => Current);
      end if;
      return (Allowed => True, Value => Current + 1);
   end Add_One_Bounded;

   function Enter_JSON_Value (Current_Nodes : Natural) return Counter_Result is
   begin
      return Add_One_Bounded
        (Current_Nodes, Stabbypossum_Sanitization_Helpers.Max_JSON_Nodes);
   end Enter_JSON_Value;

   function Enter_Container (Current_Depth : Natural) return Counter_Result is
   begin
      return Add_One_Bounded
        (Current_Depth, Stabbypossum_Sanitization_Helpers.Max_JSON_Depth);
   end Enter_Container;

   function Add_Container_Entry
     (Kind          : Container_Kind;
      Current_Count : Natural) return Counter_Result
   is
   begin
      case Kind is
         when Object_Container =>
            return Add_One_Bounded
              (Current_Count,
               Stabbypossum_Sanitization_Helpers.Max_Object_Members);
         when Array_Container =>
            return Add_One_Bounded
              (Current_Count,
               Stabbypossum_Sanitization_Helpers.Max_Array_Elements);
      end case;
   end Add_Container_Entry;

   function String_Length_Allowed
     (Context : String_Context;
      Bytes   : Natural) return Boolean
   is
   begin
      case Context is
         when Member_Name_String =>
            return
              Bytes <= Stabbypossum_Sanitization_Helpers.Max_Member_Name_Bytes;
         when Ordinary_Value_String =>
            return
              Bytes <= Stabbypossum_Sanitization_Helpers.Max_String_Value_Bytes;
         when Acquired_Body_Base64_String =>
            return
              Bytes <= Stabbypossum_Sanitization_Helpers.Max_Acquired_Base64_Bytes;
      end case;
   end String_Length_Allowed;

   function Decide_Duplicate_Key
     (Decoded_Names_Equal : Boolean) return Duplicate_Key_Decision
   is
   begin
      if Decoded_Names_Equal then
         return Duplicate_Key;
      end if;
      return Unique_Key;
   end Decide_Duplicate_Key;

   function Valid_Root_Completion
     (Mode           : Lexical_Mode;
      Depth          : Natural;
      Node_Count     : Natural;
      Trailing_Bytes : Natural) return Boolean
   is
   begin
      return Mode = JSON_Complete
        and then Depth = 0
        and then Node_Count in 1 .. Stabbypossum_Sanitization_Helpers.Max_JSON_Nodes
        and then Trailing_Bytes <= 1;
   end Valid_Root_Completion;
end Stabbypossum_JSON_Lexical_Helpers;
