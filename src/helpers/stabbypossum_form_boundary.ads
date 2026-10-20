package Stabbypossum_Form_Boundary is
   function URL_Decode (Value : String; Plus_As_Space : Boolean := True) return String;

   function Parameter (Form, Name : String) return String;

   function Parameter_Exists (Form, Name : String) return Boolean;

   function Parameter_Count (Form, Name : String) return Natural;

   function Parameters
     (Form      : String;
      Name      : String;
      Separator : Character) return String;
end Stabbypossum_Form_Boundary;
