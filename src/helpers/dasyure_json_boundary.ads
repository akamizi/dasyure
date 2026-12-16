with Ada.Strings.Unbounded;

with Dasyure_JSON_Helpers;
with Dasyure_JSON;

package Dasyure_JSON_Boundary is
   function Marshal_Object
     (Object : Dasyure_JSON.Value;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result;
   function Roundtrip_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result;

   --  External JSON APIs may return either an object (NodeInfo discovery)
   --  or an array (account/search collections). Scalars are not accepted.
   function Roundtrip_Container_Payload
     (Input   : String;
      Label   : String;
      Payload : out Ada.Strings.Unbounded.Unbounded_String)
      return Dasyure_JSON_Helpers.JSON_Check_Result;
end Dasyure_JSON_Boundary;
