package HTTP_Limits with SPARK_Mode is
   pragma Pure;
   function Host_OK (Value : String) return Boolean with Global => null;
   function Target_OK (Value : String) return Boolean with Global => null;
   function Field_OK (Value : String) return Boolean with Global => null;
   function Fits (Used, Added, Capacity : Natural) return Boolean
     with Global => null,
       Post => Fits'Result =
         (Used <= Capacity and then Added <= Capacity - Used);
end HTTP_Limits;
