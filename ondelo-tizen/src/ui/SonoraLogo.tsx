export function SonoraLogo({ size = 42 }: { size?: number }) {
  return (
    <img
      src="./logo.svg"
      alt="Ondelo"
      width={size}
      height={size}
      style={{
        width: `${size}px`,
        height: `${size}px`,
        objectFit: 'contain',
        display: 'block',
        borderRadius: '22%',
      }}
    />
  );
}

export function SonoraAppMark({ size = 136 }: { size?: number }) {
  return (
    <img
      src="./logo.svg"
      alt="Ondelo"
      width={size}
      height={size}
      style={{
        width: `${size}px`,
        height: `${size}px`,
        objectFit: 'contain',
        display: 'block',
        borderRadius: '24%',
        boxShadow: '0 18px 44px rgba(0, 0, 0, 0.58)',
      }}
    />
  );
}
