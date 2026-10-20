with Ada.Strings.Unbounded;

with Stabbypossum_JSON_Helpers;
with Stabbypossum_JSON;

package Stabbypossum_JSON_Boundary is
   function Marshal_Object
     (Object : Stabbypossum_JSON.Value;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_JSON_Helpers.JSON_Check_Result;
   function Roundtrip_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_JSON_Helpers.JSON_Check_Result;

   --  External JSON APIs may return either an object (NodeInfo discovery)
   --  or an array (account/search collections). Scalars are not accepted.
   function Roundtrip_Container_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Stabbypossum_JSON_Helpers.JSON_Check_Result;
end Stabbypossum_JSON_Boundary;
